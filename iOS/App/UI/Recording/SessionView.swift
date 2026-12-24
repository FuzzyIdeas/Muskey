import SwiftUI
import UIKit.UIGestureRecognizerSubclass

// The session view: a long recording as lines of waveform that scroll, opened from the recording screen. A pinch changes
// how much time each line holds and keeps the time under the fingers in place, and turning the iPhone sideways keeps
// the time per point, so the lines get longer. A tap on a part enables or disables it, the handles at the ends of the
// enabled parts move them with a loupe of quarter seconds, and a range across lines enables or disables everything in
// it. The kind pills turn whole kinds on and off, and their menu moves the playhead to the next part of the kind. The
// sensitivity bars sort the recording again while the lines show it. Each enabled part is a track, Join makes
// neighbouring tracks one, and tracks, parts and markers can be named where they show; a part with no name shows the
// name of its first named marker. Parts and tracks play on their own, and Play plays the enabled parts, or the whole
// recording with Play disabled parts. With Show disabled parts off, the lines show only the enabled time. The strip on
// the right is the whole recording, and a drag on it scrolls the lines.

/// What the lines draw, worked out once each time the recording's sound changes rather than for every line.
struct SessionSnapshot: Equatable {
    var duration: Double = 0
    var kinds: [SoundKind] = []
    var included: [Bool] = []
    var parts: [RecordingAnalysis.Piece] = []
    /// The enabled time, as the handles move it. A split ends one stretch and starts the next.
    var regions: [ClosedRange<Double>] = []
    var tracks: [StudioTrack] = []
    var totals: [SoundKind: Double] = [:]
    /// Where the recording's time sits on the lines.
    var map = SessionMap()
    /// The instruments heard in each part, in the order of `parts`.
    var partInstruments: [[Stem]] = []
    /// Where an instrument comes in after a long stretch without it.
    var entrances: [InstrumentEntrance] = []
    /// The everyday sounds that the classifier heard, such as a dog or a doorbell.
    var sounds: [RecordingAnalysis.Sound] = []

    init() {}

    /// `enabled` is the time that the lines show alone, nil for all of it. `instruments` are the windows whose
    /// instruments were heard, in the recording's time.
    init(analysis: RecordingAnalysis?, tracks: [StudioTrack], duration: Double, enabled: [ClosedRange<Double>]? = nil,
         instruments: [InstrumentWindow] = []) {
        self.duration = duration
        self.tracks = tracks
        map = enabled.map { SessionMap(enabled: $0, duration: duration) } ?? SessionMap(duration: duration)
        guard let analysis else { return }
        kinds = analysis.kinds()
        included = analysis.included()
        parts = analysis.parts(merging: StudioSession.merge)
        regions = StudioSound.split(analysis.regions(), at: analysis.cuts ?? [])
        sounds = analysis.sounds ?? []
        for kind in kinds { totals[kind, default: 0] += RecordingAnalysis.cell }
        guard !instruments.isEmpty else { return }
        partInstruments = parts.map { InstrumentHearing.heard(in: $0.range, windows: instruments) }
        entrances = InstrumentHearing.entrances(instruments, partStarts: parts.map(\.range.lowerBound))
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

/// Where Record in the session view records, once the session view has closed: from the end, or from the playhead with
/// Overdub or Replace.
enum SessionRecord: String, CaseIterable, Identifiable {
    case end, overdub, replace
    var id: String { rawValue }

    /// Each option reads on its own, under the control's "Record" label.
    var label: String {
        switch self {
        case .end: "At the end"
        case .overdub: "Overdub"
        case .replace: "Replace"
        }
    }
}

/// A name being typed where its track, part or marker shows.
struct SessionEditing: Equatable {
    var track: Bool
    /// The start of the track or the part, or the marker's time.
    var time: Double
    var text: String
    /// The marker being named, nil for a track or a part.
    var marker: UUID? = nil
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

/// An end of the range that a finger moves, and where the finger has it.
struct SessionRangeDrag: Equatable {
    var start: Bool
    var time: Double
}

/// The edge that the loupe magnifies: an end of an enabled part, found again by its time after each move, or an end
/// of the range.
enum SessionLoupe: Equatable {
    case part(start: Bool, time: Double)
    case range(start: Bool)

    var start: Bool {
        switch self {
        case let .part(start, _), let .range(start): start
        }
    }
}

@MainActor @Observable
final class SessionState {
    let studio: RecordingStudio
    /// Seconds on each line.
    var lineSeconds: Double
    var showSensitivity = false
    /// The marks where an instrument comes in, kept for the next session.
    var instrumentMarks = UserDefaults.standard.object(forKey: SessionState.marksKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(instrumentMarks, forKey: Self.marksKey) }
    }
    static let marksKey = "sessionInstrumentMarks"
    /// The group that shows in a short sheet over the lines, on an iPhone.
    var sheet: SessionSheet?
    /// The column of controls on an iPad held upright, closed at first. Held sideways, the column is always open.
    var inspectorOpen = false
    /// Record, the trash and Recordings, which close the session view on the recording screen.
    @ObservationIgnored var record: (SessionRecord) -> Void = { _ in }
    @ObservationIgnored var deleteRecording: () -> Void = {}
    @ObservationIgnored var openRecordings: () -> Void = {}
    /// The download of the instruments separation model, from 0 to 1, while it runs.
    var instrumentDownload: Double?
    let settings: AppSettings
    /// The disabled parts show dimmed on the lines. Off, the lines show only the enabled time, with a mark where
    /// disabled time was taken out. Kept for the next session.
    var showDisabled: Bool {
        get { settings.sessionShowDisabled }
        set { settings.sessionShowDisabled = newValue }
    }
    /// Play plays the disabled parts too, only while they show. Off, Play skips them, while a part or a track that is
    /// asked for by name plays whole either way.
    var playDisabled: Bool {
        get { settings.sessionPlayDisabled }
        set { settings.sessionPlayDisabled = newValue }
    }
    var playsEverything: Bool { showDisabled && playDisabled }
    /// The marks of everyday sounds on the lines, off at first and kept for the next session.
    var soundMarks: Bool {
        get { settings.sessionSoundMarks }
        set { settings.sessionSoundMarks = newValue }
    }
    var playing: SessionPlaying?
    var editing: SessionEditing?
    var drag: SessionDrag? {
        didSet { if drag != nil { highlight = nil } }
    }
    /// The range that Enable and Disable change, nil while none shows.
    var range: ClosedRange<Double>? {
        didSet { if range != nil { highlight = nil } }
    }
    /// The parts of the album track that the session view was opened from, marked until a range or a handle is picked
    /// up.
    var highlight: [ClosedRange<Double>]?
    /// The time that the lines scroll to once they are laid out, after the session view opened on a track.
    @ObservationIgnored var pendingTop: Double?
    /// The album track to mark once the recording's tracks are known.
    @ObservationIgnored var pendingTrack: String?
    /// Counts the seeks made while paused. The studio's position isn't observed, so the time beside the play button
    /// reads this to show the new time.
    var pausedSeeks = 0
    var rangeDrag: SessionRangeDrag?
    var loupe: SessionLoupe?
    /// Where a finger moving the playhead has it.
    var scrub: Double?
    var scroll = ScrollPosition(idType: Int.self)
    var offset: CGFloat = 0
    var viewport: CGFloat = 600
    var width: CGFloat = 390
    /// Shorter lines of waveform, for an iPhone held sideways.
    var compact = false
    /// Where the recording's time sits on the lines, as the screen worked it out for its latest look. The screen sets
    /// it before the lines read it, every time it works out what they draw.
    @ObservationIgnored var map = SessionMap()
    /// When a finger last scrolled the lines, which pauses the lines following the playhead for a while.
    @ObservationIgnored var scrolledAt = Date.distantPast
    /// The view at the top left of the lines, which the slides measure from.
    @ObservationIgnored let origin = SessionOrigin()
    @ObservationIgnored var pinchStart: (seconds: Double, time: Double, y: CGFloat)?
    /// When two fingers last pinched. A finger of a pinch that started on the playhead or a handle moves it too, so a
    /// slide that ends this close to a pinch changes nothing.
    @ObservationIgnored var pinchedAt = Date.distantPast
    var pinchedLately: Bool { Date().timeIntervalSince(pinchedAt) < 0.5 }

    // MARK: Dragging the ends of parts and of the range

    /// How far right of the end the finger landed, so that picking it up doesn't move it.
    @ObservationIgnored private var grab: CGFloat = 0

    /// Picks up an end of an enabled part: the slide moves it from here.
    func pickUpEdge(_ region: ClosedRange<Double>, start: Bool, at location: CGPoint) {
        let edge = start ? region.lowerBound : region.upperBound
        Haptics.tap()
        grab = location.x - x(edge, line: line(of: edge, end: !start))
        drag = SessionDrag(region: region, start: start, time: edge)
        loupe = .part(start: start, time: edge)
    }

    /// Moves the end that the finger has, in quarter seconds, to a silent quarter second near the finger.
    func slideEdge(to location: CGPoint, snapshot: SessionSnapshot) {
        guard let current = drag else { return }
        let raw = Self.snap(time(at: CGPoint(x: location.x - grab, y: location.y)))
        let time = snapshot.quietEdge(near: raw, reach: min(2, lineSeconds / 40))
        guard current.time != time else { return }
        Haptics.tick()
        drag = SessionDrag(region: current.region, start: current.start, time: time)
    }

    func dropEdge() {
        guard let current = drag else { return }
        drag = nil
        let edge = current.start ? current.region.lowerBound : current.region.upperBound
        guard current.time != edge, !pinchedLately else { return }
        moveEdge(of: current.region, start: current.start, to: current.time)
        loupe = .part(start: current.start, time: current.time)
    }

    /// Moves an end of an enabled part. An end of the loop on that end moves with it, so a looped part loops as it is
    /// now.
    func moveEdge(of region: ClosedRange<Double>, start: Bool, to time: Double) {
        guard let lane else { return }
        let edge = start ? region.lowerBound : region.upperBound
        if let loop = studio.loop {
            if start, abs(loop.lowerBound - edge) < 1e-6, time < loop.upperBound {
                studio.loop = time ... loop.upperBound
            } else if !start, abs(loop.upperBound - edge) < 1e-6, time > loop.lowerBound {
                studio.loop = loop.lowerBound ... time
            }
        }
        studio.moveEdge(of: lane, part: region, start: start, to: time)
    }

    /// Picks up an end of the range.
    func pickUpRangeEnd(start: Bool, at location: CGPoint) {
        guard let range else { return }
        let edge = start ? range.lowerBound : range.upperBound
        Haptics.tap()
        grab = location.x - x(edge, line: line(of: edge, end: !start))
        rangeDrag = SessionRangeDrag(start: start, time: edge)
        loupe = .range(start: start)
    }

    func slideRangeEnd(to location: CGPoint, snapshot: SessionSnapshot) {
        guard let current = rangeDrag else { return }
        let raw = Self.snap(time(at: CGPoint(x: location.x - grab, y: location.y)))
        let time = snapshot.quietEdge(near: raw, reach: min(2, lineSeconds / 40))
        guard current.time != time else { return }
        Haptics.tick()
        rangeDrag = SessionRangeDrag(start: current.start, time: time)
    }

    func dropRangeEnd() {
        if let drag = rangeDrag, let range, !pinchedLately {
            let moved = Self.moved(range, start: drag.start, to: drag.time)
            self.range = moved
            // The ends may have swapped: the loupe stays on the end that the finger moved.
            loupe = .range(start: abs(moved.lowerBound - drag.time) < 1e-9)
        }
        rangeDrag = nil
    }

    /// The shortest and longest line on an upright iPhone; a wider screen holds more on each line.
    static let minSeconds = 10.0
    static let maxSeconds = 480.0
    static let inset: CGFloat = 16
    /// The width kept on the right of the lines for the strip of kinds.
    static let strip: CGFloat = 14
    /// The lines' width on an upright iPhone, which the limits of `lineSeconds` are written for.
    static let referenceLine: CGFloat = 390 - 2 * inset - strip

    var rowHeight: CGFloat { compact ? 88 : 104 }
    var barTop: CGFloat { compact ? 20 : 24 }
    var barHeight: CGFloat { compact ? 32 : 40 }
    var baseline: CGFloat { barTop + barHeight + 2 }
    /// Where the track pills sit, inside the line's own height so that a tap on one never reaches the next line.
    var labelTop: CGFloat { baseline + 12 }

    init(studio: RecordingStudio, settings: AppSettings) {
        self.studio = studio
        self.settings = settings
        lineSeconds = Self.fit(studio.duration, rows: 9)
    }

    /// At the end, Overdub or Replace: the session view closes and the recording screen records. From a sheet, the
    /// sheet closes first, since the session view can't close under a sheet that is still on screen.
    func continueRecording(_ how: SessionRecord) {
        Haptics.tap()
        guard sheet != nil else { return record(how) }
        sheet = nil
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            self.record(how)
        }
    }

    /// Line length that shows `duration` in about `rows` lines, inside the limits.
    static func fit(_ duration: Double, rows: Int) -> Double {
        min(maxSeconds, max(minSeconds, (duration / Double(rows)).rounded(.up)))
    }

    var lane: UUID? { studio.selectedLane ?? studio.lanes.first?.id }
    var lineWidth: CGFloat { max(1, width - 2 * Self.inset - Self.strip) }
    func lineCount(_ shownDuration: Double) -> Int { max(1, Int((shownDuration / lineSeconds).rounded(.up))) }

    /// `seconds` inside the limits, which grow with the lines' width.
    func limited(_ seconds: Double) -> Double {
        let scale = Double(lineWidth / Self.referenceLine)
        return min(Self.maxSeconds * scale, max(Self.minSeconds * scale, seconds))
    }

    /// The x of a point along the lines, on its line.
    func shownX(_ shown: Double, line: Int) -> CGFloat {
        Self.inset + CGFloat((shown - Double(line) * lineSeconds) / lineSeconds) * lineWidth
    }

    /// The x of a second of the recording, on its line.
    func x(_ time: Double, line: Int) -> CGFloat { shownX(map.shown(time), line: line) }

    /// The point along the lines at a point of the coordinate space "lines".
    func shownTime(at point: CGPoint) -> Double {
        let line = max(0, Int(point.y / rowHeight))
        let fraction = min(1, max(0, Double((point.x - Self.inset) / lineWidth)))
        return min(map.duration, max(0, (Double(line) + fraction) * lineSeconds))
    }

    /// The second of the recording at a point of the coordinate space "lines".
    func time(at point: CGPoint) -> Double { map.time(shownTime(at: point)) }

    /// The line of a point along the lines: one exactly between two lines shows at the end of the first when `end`.
    func line(shown: Double, end: Bool = false) -> Int {
        let line = Int(shown / lineSeconds)
        if end, line > 0, abs(Double(line) * lineSeconds - shown) < 1e-9 { return line - 1 }
        return line
    }

    /// The line that a second of the recording shows on: an end exactly between two lines shows at the end of the first.
    func line(of time: Double, end: Bool = false) -> Int { line(shown: map.shown(time), end: end) }

    static func snap(_ time: Double) -> Double { (time / RecordingAnalysis.cell).rounded() * RecordingAnalysis.cell }

    /// The second of the recording at the top of the lines on screen.
    var topTime: Double { map.time(Double(offset / rowHeight) * lineSeconds) }

    /// Scrolls so that the line of `time` is at the top, once the lines were laid out again.
    func keepAtTop(_ time: Double) {
        let y = CGFloat(line(of: time)) * rowHeight
        Task { @MainActor in self.scroll.scrollTo(y: max(0, y)) }
    }

    // MARK: Size

    /// The lines' size changed: a wider screen keeps the time per point, so its lines hold more.
    func resize(_ size: CGSize) {
        viewport = size.height
        guard abs(size.width - width) > 0.5 else { return }
        let top = pendingTop ?? topTime, old = lineWidth
        width = size.width
        lineSeconds = limited(lineSeconds * Double(lineWidth / old))
        keepAtTop(top)
    }

    func setCompact(_ new: Bool) {
        guard new != compact else { return }
        let top = topTime
        compact = new
        keepAtTop(top)
    }

    // MARK: Pinch

    func pinchChanged(_ magnification: CGFloat, at location: CGPoint) {
        pinchedAt = Date()
        if pinchStart == nil {
            pinchStart = (lineSeconds, shownTime(at: CGPoint(x: location.x, y: location.y + offset)), location.y)
        }
        guard let start = pinchStart else { return }
        var seconds = start.seconds / Double(max(0.05, magnification))
        // Steps keep the lines from being laid out again for every point of the pinch.
        seconds = limited(seconds < 60 ? (seconds * 2).rounded() / 2 : (seconds / 2).rounded() * 2)
        guard seconds != lineSeconds else { return }
        lineSeconds = seconds
        // The time under the fingers stays on the line under them.
        let row = (start.time / seconds).rounded(.down)
        let target = CGFloat(row) * rowHeight + barTop + barHeight / 2 - start.y
        Task { @MainActor in self.scroll.scrollTo(y: max(0, target)) }
    }

    func pinchEnded() {
        pinchStart = nil
        pinchedAt = Date()
        // A finger that was sliding on a line that the zoom took away never says that it lifted.
        drag = nil
        rangeDrag = nil
        scrub = nil
    }

    // MARK: Strip

    /// The time along the lines on screen, from the top line to the bottom one.
    var onScreen: ClosedRange<Double> {
        let top = Double(offset / rowHeight) * lineSeconds
        let bottom = Double((offset + viewport) / rowHeight) * lineSeconds
        return min(top, map.duration) ... min(max(top, bottom), map.duration)
    }

    /// A finger on the strip at `fraction` of its height: the lines scroll so that the line there is in the middle.
    func scrollStrip(to fraction: Double) {
        scrolledAt = Date()
        let shown = min(1, max(0, fraction)) * map.duration
        let line = CGFloat(self.line(shown: shown))
        let content = CGFloat(lineCount(map.duration)) * rowHeight + 24
        let target = line * rowHeight + rowHeight / 2 - viewport / 2
        scroll.scrollTo(y: max(0, min(target, content - viewport)))
    }

    // MARK: Range

    /// The range as it shows, with the end that a finger moves where the finger has it.
    var shownRange: ClosedRange<Double>? {
        guard let range else { return nil }
        guard let rangeDrag else { return range }
        return Self.moved(range, start: rangeDrag.start, to: rangeDrag.time)
    }

    /// `range` with one end at `time`, the ends swapped when that end passed the other, and a quarter second at least.
    static func moved(_ range: ClosedRange<Double>, start: Bool, to time: Double) -> ClosedRange<Double> {
        let other = start ? range.upperBound : range.lowerBound
        let low = min(time, other), high = max(time, other)
        return low ... max(high, low + RecordingAnalysis.cell)
    }

    /// A tap on the lines while a range shows: the nearer end of the range comes there.
    func moveRange(to time: Double) {
        guard let range else { return }
        let time = Self.snap(time)
        let start = abs(time - range.lowerBound) < abs(time - range.upperBound)
        Haptics.tick()
        self.range = Self.moved(range, start: start, to: time)
        if loupe != nil { loupe = .range(start: start) }
    }

    func startRange(_ part: RecordingAnalysis.Piece) {
        Haptics.tap()
        range = part.range
        loupe = nil
    }

    func closeRange() {
        range = nil
        rangeDrag = nil
        if case .range = loupe { loupe = nil }
    }

    /// Enables or disables everything in the range, and closes it.
    func applyRange(enabled: Bool) {
        guard let range, let lane else { return }
        Haptics.tap()
        studio.setPart(of: lane, range, kept: enabled)
        closeRange()
    }

    // MARK: Playing

    /// Play plays the enabled parts as they are while they play, or everything with Play disabled parts. With a loop,
    /// it plays the loop over and over.
    func togglePlay() {
        if studio.state == .playing {
            studio.pause()
            playing = nil
            return
        }
        if playsEverything {
            studio.play()
            playing = .all
        } else {
            studio.playKept(from: studio.position)
            playing = studio.state == .playing ? .enabled : nil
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

    func play(from time: Double) {
        Haptics.tap()
        if studio.state == .playing { studio.pause() }
        studio.seek(to: time)
        playing = nil
        togglePlay()
    }

    func looped(_ part: RecordingAnalysis.Piece) -> Bool {
        guard let loop = studio.loop else { return false }
        return abs(loop.lowerBound - part.range.lowerBound) < 1e-6 && abs(loop.upperBound - part.range.upperBound) < 1e-6
    }

    /// Loop part: the loop is the part, and the part plays over and over, from the playhead when it plays inside the
    /// part, from the part's start otherwise. On a part that loops, the loop goes and playback goes on.
    func loop(part: RecordingAnalysis.Piece) {
        Haptics.tap()
        guard !looped(part) else {
            studio.loop = nil
            return
        }
        let position = studio.position
        let inside = studio.state == .playing && part.range.lowerBound <= position && position < part.range.upperBound
        studio.loop = part.range
        if studio.state == .playing { studio.pause() }
        studio.seek(to: inside ? position : part.range.lowerBound)
        playing = nil
        togglePlay()
    }

    /// Next for a kind: the playhead moves to the start of the next part of that kind, and keeps playing from there
    /// when it played.
    func jump(to time: Double) {
        if studio.state == .playing {
            play(from: time)
        } else {
            Haptics.tap()
            studio.seek(to: time)
            pausedSeeks += 1
        }
        reveal(time)
    }

    /// Marks the parts of the album track `file`, puts the playhead at their start and scrolls to them. Without the
    /// album, the track of the same number stands in.
    func revealTrack(_ file: String) {
        var parts = studio.sessionAlbum?.tracks.first { $0.file == file }?.parts ?? []
        if parts.isEmpty, let number = Int(file.prefix { $0.isNumber }), studio.tracks.indices.contains(number - 1) {
            parts = [studio.tracks[number - 1].range]
        }
        guard let first = parts.first else {
            pendingTrack = file
            return
        }
        pendingTrack = nil
        highlight = parts
        if studio.state != .playing, studio.state != .recording {
            studio.seek(to: first.lowerBound)
            pausedSeeks += 1
        }
        pendingTop = first.lowerBound
        keepAtTop(first.lowerBound)
    }

    /// Scrolls to the line of `time` when it is off screen.
    func reveal(_ time: Double) {
        let top = CGFloat(line(of: time)) * rowHeight
        guard top < offset || top + rowHeight > offset + viewport else { return }
        withAnimation(.easeInOut(duration: 0.35)) { scroll.scrollTo(y: max(0, top - rowHeight)) }
    }

    /// Scrolls to the playhead's line while it plays, unless a finger scrolled in the last few seconds.
    func follow(_ time: Double) {
        guard Date().timeIntervalSince(scrolledAt) > 4 else { return }
        reveal(time)
    }
}

struct SessionScreen: View {
    @State private var state: SessionState
    /// The Save sheet (the recording, its sleeve and its album) and the Share sheet, each with the name it opens with.
    /// The name is taken when the sheet opens, since a sheet's content reads an older copy of `name`.
    @State private var exporting: OpenSheet?
    @State private var sharing: OpenSheet?
    /// The name that Save gives the file.
    @State private var name = ""
    @FocusState private var naming: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(AppModel.self) private var model
    /// The screen is wider than it is tall.
    @State private var sideways = false

    /// The recording screen under the session view, which saves, records and deletes.
    let screen: RecordingScreenState

    init(screen: RecordingScreenState) {
        let state = SessionState(studio: screen.studio, settings: screen.model.settings)
        state.record = { [weak screen] how in screen?.record(after: how) }
        state.deleteRecording = { [weak screen] in screen?.deleteFromSession() }
        state.openRecordings = { [weak screen] in screen?.openRecordingsFromSession() }
        _state = State(initialValue: state)
        self.screen = screen
    }

    /// The name that the top row shows: the one typed there, or the recording's name under it.
    private var shownName: String { name.trimmingCharacters(in: .whitespaces).isEmpty ? state.studio.name : name }

    /// The controls sit in a column on the right of a full-width iPad, and in the toolbar everywhere else, also on an
    /// iPad that shares its screen with another app.
    private var usesColumn: Bool { UIDevice.current.userInterfaceIdiom == .pad && horizontalSizeClass == .regular }

    private func openSave() {
        Haptics.tap()
        naming = false
        exporting = OpenSheet(name: shownName)
    }

    /// Save as separate album: the Save sheet for a new album, next to the one saved before.
    private func openSeparate() {
        Haptics.tap()
        naming = false
        exporting = OpenSheet(name: shownName, separate: true)
    }

    /// The line under the top row in its longest form first: the length, key, tempo, tracks, date and place, then the
    /// date without its year, then the line without the date and the place.
    private func infoLines(_ snapshot: SessionSnapshot) -> [String] {
        let studio = state.studio
        let tracks = studio.tracks.count
        let head = [timeText(snapshot.duration), RecordingText.key(studio.key), RecordingText.bpm(studio.bpm),
                    tracks == 0 ? nil : tracks == 1 ? "1 track" : "\(tracks) tracks"]
        let date = studio.recordedAt
        let place = studio.sessionAlbum?.place
        let forms: [[String?]] = [
            head + [date.map { SessionExport.shortDate($0, year: true) }, place],
            head + [date.map { SessionExport.shortDate($0, year: false) }, place],
            head + [place],
            head,
        ]
        var lines: [String] = []
        for form in forms {
            let line = form.compactMap { $0 }.joined(separator: " · ")
            if !line.isEmpty, !lines.contains(line) { lines.append(line) }
        }
        return lines
    }

    /// What the lines draw, with the map that the lines then read from the state.
    private func makeSnapshot() -> SessionSnapshot {
        let studio = state.studio
        let snapshot = SessionSnapshot(analysis: state.lane.flatMap { studio.analysis(of: $0) }, tracks: studio.tracks,
                                       duration: studio.duration, enabled: state.showDisabled ? nil : studio.kept,
                                       instruments: state.lane.map { studio.instrumentWindows(of: $0) } ?? [])
        state.map = snapshot.map
        return snapshot
    }

    var body: some View {
        let studio = state.studio
        let snapshot = makeSnapshot()
        let column = usesColumn
        // Held sideways, the iPad keeps its column open; held upright, the sidebar button in the top row opens it.
        let columnShown = column && (sideways || state.inspectorOpen)
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                SessionTopRow(state: state, snapshot: snapshot, name: $name, naming: $naming, close: closeScreen,
                              info: infoLines(snapshot),
                              canShare: !studio.tracks.isEmpty, share: {
                                  Haptics.tap()
                                  naming = false
                                  sharing = OpenSheet(name: shownName)
                              }, sidebar: column && !sideways) {
                    SessionSaveButton(screen: screen, open: openSave, openSeparate: studio.sessionAlbum == nil ? nil : openSeparate,
                                      openLibrary: { if let album = studio.sessionAlbum { showAlbum(album) } }) {
                        naming = false
                        screen.saveChanges(name: shownName)
                    }
                }
                .padding(.horizontal, 16)
                if !state.compact {
                    SessionKinds(state: state, snapshot: snapshot)
                        .padding(.horizontal, 16)
                        .padding(.top, 6)
                }
                SessionLines(state: state, snapshot: snapshot)
                    .padding(.top, state.compact ? 4 : 8)
                if state.showSensitivity, !column {
                    SessionSensitivityPanel(state: state, snapshot: snapshot)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                SessionBottomRow(state: state, snapshot: snapshot, inlineToolbar: !column && state.compact)
                    .padding(.horizontal, 16)
                    .padding(.bottom, state.compact || !column ? 2 : 8)
                if !column, !state.compact {
                    SessionToolbar(state: state)
                        .padding(.horizontal, 8)
                        .overlay(alignment: .top) { SessionRowDivider() }
                }
            }
            // The groups of the toolbar open here, under the lines, so a sheet stays up while the play row turns into
            // the range's row.
            .sheet(item: $state.sheet) { sheet in
                SessionGroupSheet(state: state, snapshot: snapshot, sheet: sheet)
                    .testAnimationsOff()
            }
            if columnShown {
                SessionInspector(state: state, snapshot: snapshot)
                    .frame(width: SessionInspector.width)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .background(Theme.background.ignoresSafeArea())
        // The first measurement places the iPad's column without sliding it in.
        .onGeometryChange(for: Bool.self) { $0.size.width > $0.size.height } action: { new in
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) { sideways = new }
        }
        .animation(.easeOut(duration: 0.25), value: state.showSensitivity)
        .animation(.snappy(duration: 0.25), value: state.range != nil)
        .animation(.snappy(duration: 0.3), value: columnShown)
        .onChange(of: state.range != nil) { _, shown in
            if shown { state.sheet = nil }
        }
        .onChange(of: studio.state) { _, new in
            if new != .playing { state.playing = nil }
        }
        .onChange(of: state.showDisabled) {
            state.loupe = nil
            state.closeRange()
            state.keepAtTop(state.studio.position)
        }
        .onChange(of: verticalSizeClass, initial: true) { _, new in state.setCompact(new == .compact) }
        .onChange(of: studio.name, initial: true) { _, new in name = new }
        .onAppear {
            OrientationLock.allow("session")
            if let sheet = RecordingEntry.opensSessionSheet {
                RecordingEntry.opensSessionSheet = nil
                state.sheet = sheet
            }
            if RecordingEntry.opensSensitivity {
                RecordingEntry.opensSensitivity = false
                state.showSensitivity = true
            }
            if RecordingEntry.opensInspector {
                RecordingEntry.opensInspector = false
                state.inspectorOpen = true
            }
            if let track = RecordingEntry.revealTrack {
                RecordingEntry.revealTrack = nil
                state.revealTrack(track)
            }
            // A recording that opened a moment ago may not have its tracks yet.
            if state.pendingTrack != nil {
                Task { @MainActor in
                    for _ in 0 ..< 20 where state.pendingTrack != nil {
                        try? await Task.sleep(for: .milliseconds(150))
                        if let track = state.pendingTrack { state.revealTrack(track) }
                    }
                    state.pendingTrack = nil
                }
            }
            // A recording made before its instruments were listened for gets them now.
            studio.listenForInstruments()
        }
        .onDisappear { OrientationLock.disallow("session") }
        .tint(Theme.honeyText)
        .sheet(item: $exporting) { sheet in
            SessionExportSheet(studio: studio, initialName: sheet.name, saveRecording: { await screen.save(name: $0) },
                               close: { exporting = nil }, show: showAlbum, separate: sheet.separate)
                .presentationDragIndicator(.visible)
                .interactiveDismissDisabled(false)
        }
        .sheet(item: $sharing) { sheet in
            SessionShareSheet(studio: studio, name: sheet.name, close: { sharing = nil })
                .presentationDragIndicator(.visible)
        }
    }

    /// ✕: closes the session view and the recording screen together. The recording stays in Recordings as it is,
    /// saved or not, until it is discarded.
    private func closeScreen() {
        Haptics.tap()
        naming = false
        screen.showSession = false
        screen.close()
    }

    private func showAlbum(_ album: SessionAlbum) {
        guard let id = state.studio.recordingID else { return }
        exporting = nil
        screen.showAlbum(of: id, named: album.name)
    }
}

/// A sheet over the session view, with the name that it opens with.
private struct OpenSheet: Identifiable {
    let id = UUID()
    let name: String
    /// Save as separate album.
    var separate = false
}

/// ✕ on the left, which closes the recording screen too; the name that Save gives the file, on a faint fill so it
/// reads as a field, two lines at most and as tall as the buttons; then the sidebar button on an iPad held upright,
/// Share, and Save on the far right. The length, key, tempo, tracks, date and place go on one line under the row, across
/// the whole header. On an iPhone held sideways the kind pills take the place of the name and the line, so the lines
/// keep more of the height.
private struct SessionTopRow<Save: View>: View {
    let state: SessionState
    let snapshot: SessionSnapshot
    @Binding var name: String
    var naming: FocusState<Bool>.Binding
    let close: () -> Void
    /// The line under the row, longest form first.
    let info: [String]
    let canShare: Bool
    let share: () -> Void
    /// The sidebar button that opens and closes the column of controls, on an iPad held upright.
    let sidebar: Bool
    @ViewBuilder let save: () -> Save

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                GlassRoundButton(systemImage: "xmark", label: "Close", action: close)
                    .accessibilityIdentifier("session-close")
                if state.compact {
                    SessionKinds(state: state, snapshot: snapshot)
                } else {
                    nameField
                        // The name keeps this much of the row, and Save changes takes its short form when the rest is too narrow.
                        .frame(minWidth: 110, maxWidth: .infinity, alignment: .leading)
                }
                if sidebar {
                    let open = state.inspectorOpen
                    GlassRoundButton(systemImage: "sidebar.right", label: "Controls", tint: open ? Theme.honeyTint : nil) {
                        Haptics.tap()
                        state.inspectorOpen.toggle()
                    }
                    .accessibilityAddTraits(open ? .isSelected : [])
                    .accessibilityIdentifier("session-inspector")
                }
                GlassRoundButton(systemImage: "square.and.arrow.up", label: "Share", action: share)
                    .disabled(!canShare)
                    .opacity(canShare ? 1 : 0.4)
                    .accessibilityIdentifier("session-share")
                save()
                    .layoutPriority(1)
            }
            .frame(height: 52)
            if !state.compact, !info.isEmpty {
                // The longest form of the line that fits, and the shortest one cut at its end when none does.
                ViewThatFits(in: .horizontal) {
                    ForEach(info.indices, id: \.self) { i in
                        let line = Text(info[i])
                            .monospacedDigit()
                            .themeFont(13, .semibold)
                            .foregroundStyle(Theme.muted)
                            .lineLimit(1)
                        if i == info.count - 1 { line } else { line.fixedSize() }
                    }
                }
                .padding(.leading, 4)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("session-info")
            }
        }
    }

    private var nameField: some View {
        TextField(state.studio.name, text: $name, axis: .vertical)
            .font(Theme.font(16, .heavy))
            .foregroundStyle(Theme.ink)
            .lineLimit(1 ... 2)
            .submitLabel(.done)
            .focused(naming)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 44)
            .background(Theme.fill, in: .rect(cornerRadius: 12, style: .continuous))
            // A tap anywhere on the fill types the name, not only a tap on its letters.
            .contentShape(.rect(cornerRadius: 12))
            .onTapGesture { naming.wrappedValue = true }
            // The field wraps a long name, so Return comes in as a new line: it ends the editing instead.
            .onChange(of: name) { old, typed in
                // Only while typing: a saved name that is loaded into the field stays as it was written.
                let capitalized = naming.wrappedValue ? RecordingText.capitalized(typed, after: old) : typed
                if capitalized != typed { name = capitalized }
                guard typed.contains(where: \.isNewline) else { return }
                name = capitalized.filter { !$0.isNewline }
                naming.wrappedValue = false
            }
            .accessibilityLabel("Name")
            .accessibilityIdentifier("session-name")
    }
}

/// Save in a honey capsule, which opens the Save sheet. After a Save, with changes since, it reads Save changes on two
/// lines and writes the recording and its album again in one tap; a long press offers the sheet with other settings, and
/// the sheet for a separate album. Once the album is written, it reads Open in library until the next change.
/// Red with Retry after a save that failed, with an ✕ in its corner to put it back.
private struct SessionSaveButton: View {
    let screen: RecordingScreenState
    let open: () -> Void
    /// Save as separate album, nil while the recording has no album.
    let openSeparate: (() -> Void)?
    /// Closes the session view and shows the album in the library.
    let openLibrary: () -> Void
    let saveChanges: () -> Void

    var body: some View {
        let studio = screen.studio
        let quick = screen.quickSave
        let sheetFailed: Bool = if case .saveFailed = studio.failure { true } else { false }
        let failed = quick == .failed || sheetFailed
        let changes = screen.hasUnsavedChanges
        // Retry repeats Save changes once the recording was saved before, and opens the sheet for a first Save.
        let quickAction = quick == .failed || changes
        let busy = screen.saving || quick == .saving
        // A recording that was saved earlier has nothing to save either, while the library has its album.
        let listed = studio.hasSave && studio.recordingID.map(screen.model.library.sessions.contains) == true
        let written = !changes && !failed && quick != .saving && quick != .saved && !screen.saving && (quick == .written || listed)
        let title = failed ? "Retry" : quick == .saving ? "Saving" : quick == .saved ? "Saved" : changes ? "Save changes"
            : written ? "Open in library" : "Save"
        let twoLines = ["Save changes": "Save\nchanges", "Open in library": "Open in\nlibrary"]
        Button {
            if written { openLibrary() } else if quickAction { saveChanges() } else { open() }
        } label: {
            ViewThatFits(in: .horizontal) {
                // Save changes and Open in library on two lines, since the button is as tall as two.
                label(twoLines[title] ?? title, failed: failed, busy: quick == .saving, done: quick == .saved, dot: false)
                // The short form of Save changes, for a row with less space.
                label(title == "Save changes" ? "Save" : title, failed: failed, busy: quick == .saving, done: quick == .saved,
                      dot: title == "Save changes")
            }
            .opacity(screen.saving && quick != .saving ? 0.5 : 1)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .accessibilityLabel(title)
        .accessibilityIdentifier("session-save")
        .contextMenu {
            if changes || written, !busy {
                Button("Save with different settings", systemImage: "slider.horizontal.3", action: open)
                    .accessibilityIdentifier("session-save-sheet")
                if let openSeparate {
                    Button("Save as separate album", systemImage: "plus.square.on.square", action: openSeparate)
                        .accessibilityIdentifier("session-save-separate")
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            if failed {
                Button {
                    screen.dismissSaveFailure()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .heavy))
                        .foregroundStyle(Theme.redText)
                        .frame(width: 20, height: 20)
                        .background(Theme.card, in: .circle)
                        .overlay { Circle().strokeBorder(Theme.redTint, lineWidth: 1) }
                        .frame(width: 44, height: 44)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .offset(x: 14, y: -14)
                .accessibilityLabel("Dismiss")
                .accessibilityIdentifier("session-save-dismiss")
                .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.2), value: failed)
        .animation(.snappy(duration: 0.2), value: title)
    }

    private func label(_ text: String, failed: Bool, busy: Bool, done: Bool, dot: Bool) -> some View {
        HStack(spacing: 6) {
            if busy {
                ProgressView()
                    .controlSize(.small)
                    .tint(Theme.honeyText)
            } else if done {
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .heavy))
            }
            Text(text)
                .font(Theme.font(text.contains("\n") ? 14 : 15, .heavy))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .fixedSize()
        }
        .foregroundStyle(failed ? Theme.redText : Theme.honeyText)
        .padding(.horizontal, text.contains("\n") ? 16 : 18)
        .frame(height: 44)
        .background(failed ? Theme.redTint : Theme.honeyTint, in: .capsule)
        .overlay(alignment: .topTrailing) {
            if dot {
                Circle()
                    .fill(Theme.honeyText)
                    .frame(width: 7, height: 7)
                    .offset(x: -6, y: 6)
            }
        }
    }
}

/// A pill for each kind with its icon, its name and how long the recording has of it, which turns the whole kind on or
/// off. Its menu moves the playhead to the next part of the kind.
private struct SessionKinds: View {
    let state: SessionState
    let snapshot: SessionSnapshot

    var body: some View {
        let kept = state.studio.keptKinds
        HStack(spacing: 6) {
            ForEach(SoundKind.allCases, id: \.self) { kind in
                // The playhead is read when Next is chosen: the screen isn't drawn again for each move of the playhead.
                let next: (() -> Void)? = snapshot.parts.contains { $0.kind == kind } ? {
                    if let time = snapshot.nextPart(of: kind, after: state.studio.position) { state.jump(to: time) }
                } : nil
                KindPill(kind: kind, seconds: snapshot.totals[kind] ?? 0, on: kept.contains(kind), next: next) {
                    Haptics.tick()
                    state.studio.setKept(kind, !kept.contains(kind))
                }
            }
        }
    }
}

private struct KindPill: View {
    let kind: SoundKind
    let seconds: Double
    let on: Bool
    /// Moves the playhead to the next part of the kind, nil when the recording has none.
    let next: (() -> Void)?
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
        .contextMenu {
            if let next {
                Button("Next \(kind.title.lowercased()) part", systemImage: "arrow.right.to.line", action: next)
            }
        }
        .accessibilityLabel("\(kind.title), \(timeText(seconds))")
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("session-kind-\(kind.rawValue)")
        .modifier(NextAction(name: "Next \(kind.title.lowercased()) part", action: next))
    }
}

/// The Next action of a kind pill for VoiceOver, only while the recording has a part of that kind.
private struct NextAction: ViewModifier {
    let name: String
    let action: (() -> Void)?

    func body(content: Content) -> some View {
        if let action {
            content.accessibilityAction(named: name, action)
        } else {
            content
        }
    }
}

/// The trash at the left edge, the playhead's time beside Play, and Play; on an iPhone held sideways, the toolbar's
/// buttons between them. While a range shows: the range's ends, Disable, Enable and ✕.
private struct SessionBottomRow: View {
    @Bindable var state: SessionState
    let snapshot: SessionSnapshot
    /// The toolbar's buttons sit in this row, without their names.
    let inlineToolbar: Bool

    var body: some View {
        Group {
            if let range = state.shownRange {
                rangeRow(range)
            } else {
                playRow
            }
        }
        .frame(height: state.compact ? 52 : 64)
    }

    private var playRow: some View {
        let studio = state.studio
        return HStack(spacing: 10) {
            SessionTrashButton(state: state)
                .padding(.leading, -5)
            if inlineToolbar {
                SessionToolbar(state: state, compact: true)
                    .padding(.leading, 6)
            }
            Spacer(minLength: 0)
            let _ = state.pausedSeeks
            TimelineView(.animation(minimumInterval: 1 / 10, paused: studio.state != .playing)) { _ in
                Text(timeText(state.scrub ?? studio.position))
                    .monospacedDigit()
                    .themeFont(15, .semibold)
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                    .fixedSize()
            }
            .accessibilityIdentifier("session-time")
            PressButton(style: PressStyle()) {
                state.togglePlay()
            } label: {
                Image(systemName: studio.state == .playing ? "pause.fill" : "play.fill")
                    .symbolFont(20, .semibold)
                    .foregroundStyle(Color(Theme.honeyInk))
                    .frame(width: state.compact ? 48 : 56, height: state.compact ? 48 : 56)
                    .background(Color(Theme.honey), in: .circle)
                    .contentShape(.circle)
            }
            .accessibilityLabel(studio.state == .playing ? "Pause" : "Play")
            .accessibilityIdentifier("session-play")
        }
    }

    private func rangeRow(_ range: ClosedRange<Double>) -> some View {
        HStack(spacing: 8) {
            GlassRoundButton(systemImage: "xmark", label: "Close range") {
                Haptics.tap()
                state.closeRange()
            }
            .accessibilityIdentifier("session-range-close")
            Pill(text: "\(timeText(range.lowerBound)) to \(timeText(range.upperBound))")
                .accessibilityIdentifier("session-range-times")
            Spacer(minLength: 0)
            RangeButton(title: "Disable", tint: Theme.fill, ink: Theme.ink, identifier: "session-range-disable") {
                state.applyRange(enabled: false)
            }
            RangeButton(title: "Enable", tint: Color(Theme.honey), ink: Color(Theme.honeyInk), identifier: "session-range-enable") {
                state.applyRange(enabled: true)
            }
        }
        .transition(.opacity)
    }
}

private struct RangeButton: View {
    let title: String
    let tint: Color
    let ink: Color
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .themeFont(15, .semibold)
                .foregroundStyle(ink)
                .padding(.horizontal, 16)
                .frame(height: 44)
                .background(tint, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }
}

/// The lines, each holding `lineSeconds` of the recording, in a scroll view that a pinch zooms, with the strip of
/// kinds on the right and the loupe over the bottom of the lines while it shows.
private struct SessionLines: View {
    @Bindable var state: SessionState
    let snapshot: SessionSnapshot

    var body: some View {
        let count = state.lineCount(snapshot.map.duration)
        ScrollView(.vertical) {
            LazyVStack(spacing: 0) {
                ForEach(0 ..< count, id: \.self) { line in
                    SessionLine(state: state, snapshot: snapshot, line: line)
                        .frame(height: state.rowHeight)
                        .id(line)
                }
            }
            .overlay(alignment: .topLeading) { SessionPlayhead(state: state, snapshot: snapshot) }
            // The playhead is inside the space too, so its slide reads the same times as the handles.
            .coordinateSpace(.named("lines"))
            .background(alignment: .topLeading) { SessionLinesOrigin(origin: state.origin) }
            .padding(.bottom, 24)
        }
        .scrollPosition($state.scroll)
        // A handle or the playhead that a hold picked up takes the finger from the lines until it lifts.
        .scrollDisabled(state.drag != nil || state.scrub != nil || state.rangeDrag != nil)
        .accessibilityIdentifier("session-lines")
        .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.y + $0.contentInsets.top }) { _, y in state.offset = y }
        .onScrollPhaseChange { _, phase in
            if phase == .interacting {
                state.scrolledAt = Date()
                state.pendingTop = nil
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in state.resize(size) }
        .simultaneousGesture(
            MagnifyGesture()
                .onChanged { value in state.pinchChanged(value.magnification, at: value.startLocation) }
                .onEnded { _ in state.pinchEnded() }
        )
        .overlay(alignment: .trailing) {
            SessionStrip(state: state, snapshot: snapshot)
                .padding(.vertical, 6)
        }
        .overlay {
            if !snapshot.map.whole, snapshot.map.duration <= 0 {
                Text("No enabled parts")
                    .themeFont(15, .semibold)
                    .foregroundStyle(Theme.muted)
                    .accessibilityIdentifier("session-empty")
            }
        }
        .overlay(alignment: .bottom) {
            if state.loupe != nil {
                SessionLoupeCard(state: state, snapshot: snapshot)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.25), value: state.loupe != nil)
        .task(id: state.studio.state) {
            while state.studio.state == .playing, !Task.isCancelled {
                state.follow(state.studio.position)
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }
}

/// One line: the bars in the colour of their kind (faint where disabled), a thick line under the enabled time, the
/// parts that a tap enables or disables, the handles at the ends of the enabled parts, the markers, the range, the
/// marks where disabled time was taken out, and the names of the tracks and parts that start on it.
private struct SessionLine: View {
    let state: SessionState
    let snapshot: SessionSnapshot
    let line: Int

    var body: some View {
        let map = snapshot.map
        let seconds = state.lineSeconds
        let from = Double(line) * seconds, to = min(map.duration, from + seconds)
        let pieces = map.pieces(from: from, to: to)
        let columns = max(1, Int(state.lineWidth / 3.2))
        let peaks = pieces.map { piece in
            state.studio.peaks(lane: nil, columns: max(1, Int((piece.length / seconds * Double(columns)).rounded())), in: piece.range)
        }
        let drag = state.drag
        let range = state.shownRange
        // Read here rather than in the Canvas, so a change draws the line again.
        let highlight = state.highlight ?? [], loop = state.studio.loop
        let markers = shownMarkers()
        let parts = snapshot.parts.filter { part in
            let a = map.shown(part.range.lowerBound), b = map.shown(part.range.upperBound)
            return b > from + 1e-9 && a < to - 1e-9 && b - a > 1e-6
        }
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                draw(&context, pieces: pieces, peaks: peaks, columns: columns, drag: drag, range: range, highlight: highlight,
                     markers: markers.map { $0.marker }, parts: parts, from: from, to: to)
                if let loop { drawLoop(&context, loop, from: from, to: to) }
            }
            ForEach(parts, id: \.range) { part in
                partTarget(part, from: from, to: to)
            }
            // A split shows as a gap through the bars, where two parts meet that are kept or left out together.
            if map.whole {
                ForEach(state.studio.partCuts.filter { $0 > from + 1e-9 && $0 < to - 1e-9 }, id: \.self) { cut in
                    Rectangle()
                        .fill(Theme.background)
                        .frame(width: 2, height: state.barHeight + 2)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .position(x: state.x(cut, line: line), y: state.barTop + state.barHeight / 2)
                }
            }
            if !map.whole {
                ForEach(gaps(from: from, to: to), id: \.at) { gap in
                    SessionGapMark(state: state, snapshot: snapshot, gap: gap)
                        .position(x: state.shownX(gap.at, line: line), y: state.barTop + state.barHeight / 2)
                }
            }
            ForEach(edges(from: from, to: to), id: \.id) { edge in
                if edge.copy {
                    SessionHandleShape(color: Color(Theme.honey), active: true, barHeight: state.barHeight, start: edge.start,
                                       time: timeText(edge.time))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .position(x: state.x(edge.time, line: line), y: state.baseline)
                } else {
                    SessionHandle(state: state, snapshot: snapshot, region: edge.region, start: edge.start, atSplit: edge.atSplit)
                        .opacity(edge.away ? 0 : 1)
                        .position(x: state.x(edge.away ? edge.home : edge.time, line: line) + (edge.atSplit ? SessionHandleShape.shift(start: edge.start) : 0),
                                  y: state.baseline)
                }
            }
            if let original = state.range {
                ForEach([true, false], id: \.self) { start in
                    rangeHandle(original, start: start)
                }
            }
            SessionLabelRow {
                ForEach(snapshot.tracks.filter { state.line(of: $0.range.lowerBound) == line }) { track in
                    trackLabel(track)
                        .layoutValue(key: SessionLabelX.self, value: max(SessionState.inset, state.x(track.range.lowerBound, line: line) + 8))
                }
            }
            .padding(.trailing, SessionState.inset + SessionState.strip)
            .offset(y: state.labelTop)
            ForEach(parts.filter { state.line(of: $0.range.lowerBound) == line && map.shown($0.range.lowerBound) >= from - 1e-9 }, id: \.range) { part in
                partLabel(part, markers: markers)
            }
            ForEach(markers) { item in
                markerFlag(item.marker, number: item.number)
            }
            let entrances = shownEntrances(markers: markers)
            ForEach(entrances, id: \.entrances.first) { mark in
                SessionEntranceMark(entrances: mark.entrances) { time in
                    state.play(from: time)
                }
                .position(x: mark.x, y: state.barTop - 10)
            }
            ForEach(shownSounds(markers: markers, entrances: entrances), id: \.sound.start) { mark in
                SessionSoundMark(sound: mark.sound)
                    .position(x: mark.x, y: state.barTop - 10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    // MARK: Drawing

    private func draw(_ context: inout GraphicsContext, pieces: [SessionMap.Segment], peaks: [[Float]], columns: Int,
                      drag: SessionDrag?, range: ClosedRange<Double>?, highlight: [ClosedRange<Double>], markers: [StudioMarker],
                      parts: [RecordingAnalysis.Piece], from: Double, to: Double) {
        let bar = max(1, state.lineWidth / CGFloat(columns) * 0.62)
        let bottom = state.barTop + state.barHeight
        let change = drag?.change
        let enabled = { (t: Double) -> Bool in
            if let change, change.range.contains(t) { return change.enabled }
            return snapshot.enabled(at: t)
        }
        // Each part on a faint background in the colour of its kind, a little apart from the next, so the stretch that a
        // tap enables or disables shows.
        let map = snapshot.map
        for part in parts {
            let x0 = state.shownX(max(map.shown(part.range.lowerBound), from), line: line) + 1
            let x1 = state.shownX(min(map.shown(part.range.upperBound), to), line: line) - 1
            guard x1 - x0 > 1 else { continue }
            let on = enabled((part.range.lowerBound + part.range.upperBound) / 2)
            context.fill(Path(roundedRect: CGRect(x: x0, y: state.barTop - 4, width: x1 - x0, height: state.baseline + 5 - state.barTop),
                              cornerRadius: 5),
                         with: .color(part.kind.color.opacity(on ? 0.1 : 0.045)))
        }
        // The parts of the track that the session view was opened from: a band behind the bars, as a range has.
        for part in highlight {
            for piece in pieces {
                let low = max(piece.range.lowerBound, part.lowerBound), high = min(piece.range.upperBound, part.upperBound)
                guard high > low else { continue }
                let x0 = state.x(low, line: line), x1 = state.x(high, line: line)
                context.fill(Path(roundedRect: CGRect(x: x0, y: state.barTop - 6, width: x1 - x0, height: state.barHeight + 14), cornerRadius: 6),
                             with: .color(Theme.ink.opacity(0.08)))
            }
        }
        // The range: a band behind the bars.
        if let range {
            for piece in pieces {
                let low = max(piece.range.lowerBound, range.lowerBound), high = min(piece.range.upperBound, range.upperBound)
                guard high > low else { continue }
                let x0 = state.x(low, line: line), x1 = state.x(high, line: line)
                context.fill(Path(roundedRect: CGRect(x: x0, y: state.barTop - 6, width: x1 - x0, height: state.barHeight + 14), cornerRadius: 6),
                             with: .color(Theme.ink.opacity(0.08)))
            }
        }
        for (piece, levels) in zip(pieces, peaks) {
            let count = levels.count
            guard count > 0 else { continue }
            let x0 = state.shownX(piece.start, line: line), width = state.shownX(piece.end, line: line) - x0
            let pitch = width / CGFloat(count), step = piece.length / Double(count)
            for c in 0 ..< count {
                let peak = levels[c]
                guard peak >= 0 else { break }
                let mid = piece.range.lowerBound + (Double(c) + 0.5) * step
                let height = max(1.5, CGFloat(peak) * state.barHeight)
                let x = x0 + CGFloat(c) * pitch + (pitch - bar) / 2
                let color = snapshot.kind(at: mid).color
                context.fill(Path(roundedRect: CGRect(x: x, y: bottom - height, width: bar, height: height), cornerRadius: bar / 2),
                             with: .color(enabled(mid) ? color : color.opacity(0.28)))
            }
        }
        // The markers: a thin line through the bars, under the marker's number.
        for marker in markers {
            let x = state.x(marker.time, line: line)
            context.fill(Path(CGRect(x: x - 0.5, y: state.barTop - 2, width: 1, height: state.barHeight + 4)),
                         with: .color(Theme.muted.opacity(0.45)))
        }
        // The line under the bars: thick and honey under the enabled time, thin under the rest, with a gap where a part
        // ends and the next one starts.
        let cell = RecordingAnalysis.cell
        for piece in pieces {
            var t = piece.range.lowerBound
            let to = piece.range.upperBound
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
                    context.fill(Path(roundedRect: CGRect(x: x0, y: state.baseline - height / 2, width: x1 - x0, height: height),
                                      cornerRadius: height / 2),
                                 with: .color(on ? Color(Theme.honey) : Theme.muted.opacity(0.3)))
                }
                t = end
            }
        }
    }

    /// The loop: a honey outline around its time, the colour of the loop's tabs on the recording screen, open on the side
    /// where it goes on from the line before or to the line after.
    private func drawLoop(_ context: inout GraphicsContext, _ loop: ClosedRange<Double>, from: Double, to: Double) {
        let map = snapshot.map
        let a = map.shown(loop.lowerBound), b = map.shown(loop.upperBound)
        guard b > from + 1e-9, a < to - 1e-9 else { return }
        let starts = a >= from - 1e-9, ends = b <= to + 1e-9
        let x0 = state.shownX(max(a, from), line: line) - (starts ? 2 : 0)
        let x1 = state.shownX(min(b, to), line: line) + (ends ? 2 : 0)
        let top = state.barTop - 7, bottom = state.baseline + 4
        let r = min(6, max(0, (x1 - x0) / 2))
        var path = Path()
        path.move(to: CGPoint(x: starts ? x0 + r : x0, y: top))
        path.addLine(to: CGPoint(x: ends ? x1 - r : x1, y: top))
        if ends {
            path.addArc(tangent1End: CGPoint(x: x1, y: top), tangent2End: CGPoint(x: x1, y: top + r), radius: r)
            path.addLine(to: CGPoint(x: x1, y: bottom - r))
            path.addArc(tangent1End: CGPoint(x: x1, y: bottom), tangent2End: CGPoint(x: x1 - r, y: bottom), radius: r)
        } else {
            path.move(to: CGPoint(x: x1, y: bottom))
        }
        path.addLine(to: CGPoint(x: starts ? x0 + r : x0, y: bottom))
        if starts {
            path.addArc(tangent1End: CGPoint(x: x0, y: bottom), tangent2End: CGPoint(x: x0, y: bottom - r), radius: r)
            path.addLine(to: CGPoint(x: x0, y: top + r))
            path.addArc(tangent1End: CGPoint(x: x0, y: top), tangent2End: CGPoint(x: x0 + r, y: top), radius: r)
        }
        context.stroke(path, with: .color(Color(Theme.honey)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
    }

    // MARK: Parts

    /// A tap enables or disables the part, or moves the nearer end of the range there while one shows, and a long press
    /// offers to play or name it.
    private func partTarget(_ part: RecordingAnalysis.Piece, from: Double, to: Double) -> some View {
        let map = snapshot.map
        let x0 = state.shownX(max(map.shown(part.range.lowerBound), from), line: line)
        let x1 = state.shownX(min(map.shown(part.range.upperBound), to), line: line)
        let own = state.studio.partName(part.range)
        let name = own ?? StudioSound.markerName(part.range, markers: state.studio.markers)
        let looped = state.looped(part) ? ", looped" : ""
        let label = "\(name ?? part.kind.title), \(part.included ? "enabled" : "disabled")\(looped), \(timeText(part.range.lowerBound)) to \(timeText(part.range.upperBound))"
        return Color.clear
            .frame(width: max(1, x1 - x0), height: state.baseline + 8 - (state.barTop - 10))
            .contentShape(Rectangle())
            .onTapGesture(coordinateSpace: .named("lines")) { location in
                if state.range != nil {
                    state.moveRange(to: state.time(at: location))
                    return
                }
                guard let lane = state.lane else { return }
                Haptics.tick()
                state.studio.setPart(of: lane, part.range, kept: !part.included)
            }
            // A slide to the left or right that starts on a handle moves the handle. The part lies over the handles at
            // its ends and takes their touches, so it picks the handle up itself. Anywhere else the slide puts the
            // playhead under the finger and moves it with the finger, and the recording plays from there.
            .gesture(SessionHoldDrag(origin: state.origin, holds: false) { phase, location in slide(phase, location) })
            .contextMenu {
                Button("Play part", systemImage: "play.fill") { state.play(part: part) }
                Toggle("Loop part", systemImage: "repeat", isOn: Binding(get: { state.looped(part) }, set: { _ in state.loop(part: part) }))
                Button("Play from here", systemImage: "forward.end.fill") {
                    state.play(from: part.range.lowerBound)
                }
                Button(own == nil ? "Name part" : "Rename part", systemImage: "character.cursor.ibeam") {
                    state.editing = SessionEditing(track: false, time: part.range.lowerBound, text: own ?? "")
                }
                Button(part.included ? "Disable part" : "Enable part", systemImage: part.included ? "minus.circle" : "plus.circle") {
                    guard let lane = state.lane else { return }
                    state.studio.setPart(of: lane, part.range, kept: !part.included)
                }
                Button("Select range", systemImage: "arrow.left.and.right") { state.startRange(part) }
                if state.studio.partCuts.contains(where: { abs($0 - part.range.lowerBound) < 1e-6 }) {
                    Button("Join with previous part", systemImage: "arrow.right.and.line.vertical.and.arrow.left") {
                        Haptics.tick()
                        state.studio.joinPart(at: part.range.lowerBound)
                    }
                }
            } preview: {
                SessionPartPreview(part: part, name: name)
            }
            .offset(x: x0, y: state.barTop - 10)
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: part.included ? "Disable part" : "Enable part") {
                guard let lane = state.lane else { return }
                state.studio.setPart(of: lane, part.range, kept: !part.included)
            }
            .accessibilityAction(named: "Play part") { state.play(part: part) }
            .accessibilityAction(named: "Loop part") { state.loop(part: part) }
            .accessibilityAction(named: "Select range") { state.startRange(part) }
    }

    private func slide(_ phase: SessionHoldDrag.Phase, _ location: CGPoint) {
        switch phase {
        case .began:
            if let end = rangeEnd(near: location) {
                state.pickUpRangeEnd(start: end, at: location)
            } else if let edge = edge(near: location) {
                state.pickUpEdge(edge.region, start: edge.start, at: location)
            } else {
                Haptics.tap()
                state.scrub = state.time(at: location)
            }
        case .changed:
            if state.rangeDrag != nil {
                state.slideRangeEnd(to: location, snapshot: snapshot)
            } else if state.drag != nil {
                state.slideEdge(to: location, snapshot: snapshot)
            } else {
                state.scrub = state.time(at: location)
            }
        case .ended:
            if state.rangeDrag != nil {
                state.dropRangeEnd()
            } else if state.drag != nil {
                state.dropEdge()
            } else {
                if let time = state.scrub, !state.pinchedLately { state.studio.seek(to: time) }
                state.scrub = nil
            }
        case .cancelled:
            state.rangeDrag = nil
            state.drag = nil
            state.scrub = nil
        }
    }

    /// How near a handle a slide has to start to move it: the handle's width.
    private static let handleReach: CGFloat = 18

    /// The handle of an enabled part on this line nearest to where the finger came down, within reach.
    private func edge(near location: CGPoint) -> Edge? {
        let map = snapshot.map
        let from = Double(line) * state.lineSeconds, to = min(map.duration, from + state.lineSeconds)
        return edges(from: from, to: to).filter { !$0.copy }
            .map { edge in
                let distance = location.x - state.x(edge.time, line: line)
                // Both handles of a split are at one time: a slide takes the one on its side.
                let other = edge.atSplit && (distance < 0) == edge.start
                return (edge, other ? .infinity : abs(distance))
            }
            .filter { $0.1 <= Self.handleReach }
            .min { $0.1 < $1.1 }?.0
    }

    /// The end of the range on this line nearest to where the finger came down, within reach: true for its start.
    private func rangeEnd(near location: CGPoint) -> Bool? {
        guard let range = state.range else { return nil }
        return [true, false].compactMap { start -> (Bool, CGFloat)? in
            let time = start ? range.lowerBound : range.upperBound
            guard state.line(of: time, end: !start) == line else { return nil }
            let distance = abs(state.x(time, line: line) - location.x)
            return distance <= Self.handleReach ? (start, distance) : nil
        }
        .min { $0.1 < $1.1 }?.0
    }

    @ViewBuilder
    private func partLabel(_ part: RecordingAnalysis.Piece, markers: [MarkerItem]) -> some View {
        let x = state.x(part.range.lowerBound, line: line)
        // A marker's number at the start of the part pushes the name past it.
        let shift: CGFloat = markers.contains { abs(state.x($0.marker.time, line: line) - x) < 14 } ? 14 : 0
        if let editing = state.editing, !editing.track, editing.marker == nil, abs(editing.time - part.range.lowerBound) < 1e-9 {
            SessionNameField(state: state, placeholder: "Part name")
                .frame(width: min(200, state.lineWidth - (x - SessionState.inset)))
                .offset(x: x, y: -2)
        } else {
            let name = state.studio.partName(part.range) ?? StudioSound.markerName(part.range, markers: state.studio.markers)
            let stems = snapshot.parts.firstIndex(of: part).flatMap { snapshot.partInstruments.indices.contains($0) ? snapshot.partInstruments[$0] : nil } ?? []
            if name != nil || !stems.isEmpty {
                // The label stops before the next mark on the line, and before the line's end.
                let next = markX(after: x + shift, markers: markers) ?? SessionState.inset + state.lineWidth
                HStack(spacing: 5) {
                    if let name {
                        Text(name)
                            .themeFont(12, .semibold)
                            .foregroundStyle(Theme.muted)
                            .lineLimit(1)
                    }
                    // Glyphs that don't fit before the next mark are left out whole rather than cut.
                    if !stems.isEmpty {
                        ViewThatFits(in: .horizontal) {
                            ForEach(Array(stride(from: stems.count, through: 1, by: -1)), id: \.self) { count in
                                SessionPartInstruments(stems: Array(stems.prefix(count)))
                                    .fixedSize()
                            }
                            Color.clear.frame(width: 0, height: 0)
                        }
                        .layoutPriority(-1)
                    }
                }
                .frame(maxWidth: max(24, next - x - shift - 6), alignment: .leading)
                .clipped()
                .offset(x: x + shift, y: 2)
                .allowsHitTesting(false)
            }
        }
    }

    // MARK: Instruments

    /// The marks where instruments come in on this line, one for those that come in within a mark's width of each
    /// other, at their first time and moved past a marker's number at the same place. None while the marks are off,
    /// and none in time that the lines leave out.
    private func shownEntrances(markers: [MarkerItem]) -> [(entrances: [InstrumentEntrance], x: CGFloat)] {
        guard state.instrumentMarks else { return [] }
        let map = snapshot.map
        var marks: [(entrances: [InstrumentEntrance], x: CGFloat)] = []
        for entrance in snapshot.entrances where state.line(of: entrance.time) == line && (map.whole || snapshot.enabled(at: entrance.time)) {
            let x = state.x(entrance.time, line: line)
            if let last = marks.last, x - last.x < 14 * CGFloat(last.entrances.count) + 20 {
                marks[marks.count - 1].entrances.append(entrance)
            } else {
                let shifted = markers.contains { abs(state.x($0.marker.time, line: line) - x) < 18 } ? x + 20 : x
                marks.append(([entrance], shifted))
            }
        }
        return marks
    }

    /// The left edge of the first marker number, instrument mark or sound mark after `x` on this line.
    private func markX(after x: CGFloat, markers: [MarkerItem]) -> CGFloat? {
        let shown = shownEntrances(markers: markers)
        let entrances = shown.map { $0.x - Self.entranceHalf($0.entrances.count) }
        let sounds = shownSounds(markers: markers, entrances: shown).map { $0.x - SessionSoundMark.half - 2 }
        let marks = markers.map { state.x($0.marker.time, line: line) - 10 } + entrances + sounds
        return marks.filter { $0 > x + 14 }.min()
    }

    /// Half the width of an instrument mark with `count` glyphs.
    private static func entranceHalf(_ count: Int) -> CGFloat { 7 * CGFloat(count) + 4 }

    // MARK: Sounds

    /// The everyday sounds on this line while Sound marks is on, each at its start and moved right past a marker's
    /// number, an instrument mark or the sound mark before it at the same place. None in time that the lines leave
    /// out.
    private func shownSounds(markers: [MarkerItem], entrances: [(entrances: [InstrumentEntrance], x: CGFloat)])
        -> [(sound: RecordingAnalysis.Sound, x: CGFloat)] {
        guard state.soundMarks, !snapshot.sounds.isEmpty else { return [] }
        let map = snapshot.map
        let gap: CGFloat = 2
        var marks: [(sound: RecordingAnalysis.Sound, x: CGFloat)] = []
        for sound in snapshot.sounds where state.line(of: sound.start) == line && (map.whole || snapshot.enabled(at: sound.start)) {
            var x = state.x(sound.start, line: line)
            if markers.contains(where: { abs(state.x($0.marker.time, line: line) - x) < 18 }) { x += 20 }
            for entrance in entrances {
                let reach = Self.entranceHalf(entrance.entrances.count) + SessionSoundMark.half + gap
                if abs(entrance.x - x) < reach { x = entrance.x + reach }
            }
            if let last = marks.last, x - last.x < 2 * SessionSoundMark.half + gap { x = last.x + 2 * SessionSoundMark.half + gap }
            marks.append((sound, x))
        }
        return marks
    }

    // MARK: Markers

    /// A marker that shows on this line, with its number.
    private struct MarkerItem: Identifiable {
        let marker: StudioMarker
        let number: Int
        var id: UUID { marker.id }
    }

    private func shownMarkers() -> [MarkerItem] {
        state.studio.markers.enumerated().compactMap { i, marker in
            state.line(of: marker.time) == line ? MarkerItem(marker: marker, number: i + 1) : nil
        }
    }

    @ViewBuilder
    private func markerFlag(_ marker: StudioMarker, number: Int) -> some View {
        let x = state.x(marker.time, line: line)
        if let editing = state.editing, editing.marker == marker.id {
            SessionNameField(state: state, placeholder: "Marker name")
                .frame(width: min(200, state.lineWidth - (x - SessionState.inset)))
                .offset(x: x, y: -2)
        } else {
            Menu {
                Button(marker.name == nil ? "Name marker" : "Rename marker", systemImage: "character.cursor.ibeam") {
                    state.editing = SessionEditing(track: false, time: marker.time, text: marker.name ?? "", marker: marker.id)
                }
                Button("Play from here", systemImage: "forward.end.fill") {
                    state.play(from: marker.time)
                }
            } label: {
                Text("\(number)")
                    .monospacedDigit()
                    .themeFont(10, .heavy)
                    .foregroundStyle(Theme.background)
                    .padding(.horizontal, 4)
                    .frame(minWidth: 16, minHeight: 16)
                    .background(Theme.muted.opacity(0.75), in: .capsule)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .position(x: x, y: state.barTop - 10)
            .accessibilityLabel(marker.name.map { "Marker \(number), \($0)" } ?? "Marker \(number)")
            .accessibilityIdentifier("session-marker-\(number)")
        }
    }

    // MARK: Gaps

    /// The marks of disabled time on this line. One at the very end shows at the end of the last line.
    private func gaps(from: Double, to: Double) -> [SessionMap.Gap] {
        let map = snapshot.map
        guard map.duration > 0 else { return [] }
        return map.gaps.filter { gap in
            let end = gap.at >= map.duration - 1e-9 && gap.at > 0
            return state.line(shown: gap.at, end: end) == line
        }
    }

    // MARK: Handles

    /// The identity leaves out the time, since a handle that SwiftUI made again in the middle of a slide would lose
    /// the finger.
    private struct Edge: Identifiable {
        var id: String { "\(region.lowerBound)-\(region.upperBound)-\(start)\(copy ? "-copy" : "")" }
        let region: ClosedRange<Double>
        let start: Bool
        let time: Double
        /// The finger moved it to another line: it stays here, out of sight, so that the slide goes on.
        var away = false
        /// The look of the handle that the finger moves, on the line where the finger has it, without a gesture.
        var copy = false
        /// The part before or after it goes on at the same time, with a handle of its own.
        var atSplit = false
        var home: Double { start ? region.lowerBound : region.upperBound }
    }

    /// The ends of the enabled parts that show on this line, one of them where the finger has it. None while the
    /// lines show only the enabled time, or while a range shows.
    private func edges(from: Double, to: Double) -> [Edge] {
        guard snapshot.map.whole, state.range == nil else { return [] }
        let drag = state.drag
        let regions = snapshot.regions
        return regions.indices.flatMap { index -> [Edge] in
            let region = regions[index]
            return [true, false].flatMap { start -> [Edge] in
                let atSplit = start ? index > 0 && regions[index - 1].upperBound > region.lowerBound - 1e-6
                    : index + 1 < regions.count && regions[index + 1].lowerBound < region.upperBound + 1e-6
                let home = state.line(of: start ? region.lowerBound : region.upperBound, end: !start)
                guard let drag, drag.region == region, drag.start == start else {
                    return home == line ? [Edge(region: region, start: start, time: start ? region.lowerBound : region.upperBound, atSplit: atSplit)] : []
                }
                // The handle that the finger moves stays on the line where it was picked up, and a copy of it shows
                // on the line where the finger has it.
                let now = state.line(of: drag.time, end: !start)
                if home == line { return [Edge(region: region, start: start, time: drag.time, away: now != line)] }
                return now == line ? [Edge(region: region, start: start, time: drag.time, copy: true)] : []
            }
        }
    }

    /// An end of the range. The end that the finger moves stays on the line where it was picked up, out of sight
    /// once the finger takes it to another line, where a copy of it shows.
    @ViewBuilder
    private func rangeHandle(_ original: ClosedRange<Double>, start: Bool) -> some View {
        let home = start ? original.lowerBound : original.upperBound
        let homeLine = state.line(of: home, end: !start)
        let dragged = state.rangeDrag?.start == start ? state.rangeDrag?.time : nil
        let time = dragged ?? home
        let now = state.line(of: time, end: !start)
        if homeLine == line {
            SessionRangeHandle(state: state, snapshot: snapshot, start: start)
                .opacity(now == line ? 1 : 0)
                .position(x: state.x(now == line ? time : home, line: line), y: state.baseline)
        } else if now == line {
            SessionHandleShape(color: Theme.ink, active: true, barHeight: state.barHeight, start: start, time: timeText(time))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .position(x: state.x(time, line: line), y: state.baseline)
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

/// A thin mark where disabled time was taken out of the lines. A tap enables the part that was there; a stretch with
/// more than one part offers each of them, and all of them.
private struct SessionGapMark: View {
    let state: SessionState
    let snapshot: SessionSnapshot
    let gap: SessionMap.Gap

    var body: some View {
        let parts = snapshot.parts.filter { !$0.included && $0.range.lowerBound < gap.range.upperBound - 1e-9 && gap.range.lowerBound < $0.range.upperBound - 1e-9 }
        let mark = Capsule()
            .fill(Theme.muted.opacity(0.55))
            .frame(width: 2, height: state.barHeight)
            .frame(width: 24, height: state.barHeight + 12)
            .contentShape(Rectangle())
        let index = snapshot.map.gaps.firstIndex(of: gap) ?? 0
        Group {
            if parts.count > 1 {
                Menu {
                    ForEach(parts, id: \.range) { part in
                        Button("Enable \(part.kind.title), \(timeText(part.range.lowerBound)) to \(timeText(part.range.upperBound))",
                               systemImage: part.kind.symbol) { enable([part.range]) }
                    }
                    Button("Enable all", systemImage: "plus.circle") { enable(parts.map(\.range)) }
                } label: {
                    mark
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
            } else {
                mark.onTapGesture { enable(parts.isEmpty ? [gap.range] : parts.map(\.range)) }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { enable(parts.isEmpty ? [gap.range] : parts.map(\.range)) }
            }
        }
        .accessibilityLabel(label(parts))
        .accessibilityIdentifier("session-gap-\(index)")
    }

    private func label(_ parts: [RecordingAnalysis.Piece]) -> String {
        guard let first = parts.first else {
            return "Disabled part, \(timeText(gap.range.lowerBound)) to \(timeText(gap.range.upperBound))"
        }
        let kinds = Set(parts.map(\.kind)).count == 1 ? first.kind.title : parts.map(\.kind.title).joined(separator: ", ")
        return "Disabled part, \(kinds), \(timeText(gap.range.lowerBound)) to \(timeText(gap.range.upperBound))"
    }

    private func enable(_ ranges: [ClosedRange<Double>]) {
        guard let lane = state.lane else { return }
        Haptics.tick()
        for range in ranges { state.studio.setPart(of: lane, range, kept: true) }
    }
}

/// A short hold, or a slide to the left or right: how a handle or the playhead is picked up, and how a slide inside a
/// part moves the playhead. A slide up or down fails before it begins, so it scrolls the lines. UIKit's long press
/// fails as soon as a finger moves before the hold is long enough, so it can't take a slide that starts at once.
private struct SessionHoldDrag: UIGestureRecognizerRepresentable {
    enum Phase { case began, changed, ended, cancelled }
    let origin: SessionOrigin
    /// A hold picks it up too. Without it, only a slide to the left or right does, and a long press stays free for
    /// the part's menu.
    var holds = true
    var action: (Phase, CGPoint) -> Void

    func makeUIGestureRecognizer(context: Context) -> SessionPickUp {
        let recognizer = SessionPickUp()
        recognizer.holds = holds
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: SessionPickUp, context: Context) {
        recognizer.holds = holds
    }

    func handleUIGestureRecognizerAction(_ recognizer: SessionPickUp, context: Context) {
        // UIKit tells where the finger is on the lines. SwiftUI's converter asks the view that the gesture is on, and stops
        // the app when a zoom took that view's line away under the finger.
        guard let view = origin.view, view.window != nil else { return action(.cancelled, .zero) }
        let location = recognizer.location(in: view)
        switch recognizer.state {
        case .began:
            // Where the finger came down, so that a slide moves the handle by all of its travel.
            action(.began, CGPoint(x: location.x - recognizer.travelled.x, y: location.y - recognizer.travelled.y))
        case .changed: action(.changed, location)
        case .ended: action(.ended, location)
        case .cancelled, .failed: action(.cancelled, location)
        default: break
        }
    }
}

/// The view at the top left of the coordinate space "lines", so that UIKit can say where a finger is in it.
@MainActor
final class SessionOrigin {
    weak var view: UIView?
}

private struct SessionLinesOrigin: UIViewRepresentable {
    let origin: SessionOrigin

    func makeUIView(context _: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        origin.view = view
        return view
    }

    func updateUIView(_ view: UIView, context _: Context) { origin.view = view }
}

/// Begins after a hold of 0.15 s that moved less than 8 points, or once one finger moved 8 points more to the left or
/// right than up or down. It fails on a slide up or down and when a second finger comes down, as for a pinch.
final class SessionPickUp: UIGestureRecognizer {
    var holds = true
    /// How far the finger had moved when a slide began.
    private(set) var travelled: CGPoint = .zero
    private var start: CGPoint?
    private var hold: DispatchWorkItem?

    static let slack: CGFloat = 8

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        guard start == nil, touches.count == 1 else {
            state = state == .began || state == .changed ? .cancelled : .failed
            return
        }
        start = location(in: view)
        guard holds else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.state == .possible else { return }
            self.state = .began
        }
        hold = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: item)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        guard let start else { return }
        let point = location(in: view)
        let dx = point.x - start.x, dy = point.y - start.y
        switch state {
        case .possible:
            if abs(dx) > Self.slack, abs(dx) > abs(dy) * 1.2 {
                hold?.cancel()
                travelled = CGPoint(x: dx, y: dy)
                state = .began
            } else if hypot(dx, dy) > Self.slack {
                state = .failed
            }
        case .began, .changed:
            state = .changed
        default:
            break
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        state = state == .began || state == .changed ? .ended : .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        state = state == .began || state == .changed ? .cancelled : .failed
    }

    /// The lines' scroll may begin on the same slide; it stops once the drag begins, as the lines don't scroll while
    /// something is dragged.
    override func canBePrevented(by preventing: UIGestureRecognizer) -> Bool {
        !(preventing is UIPanGestureRecognizer && preventing.view is UIScrollView)
    }

    /// A slide inside a part waits for the handle under the finger, so a slide from a handle moves the handle and not
    /// the playhead.
    override func shouldRequireFailure(of other: UIGestureRecognizer) -> Bool {
        guard !holds, let other = other as? SessionPickUp else { return false }
        return other.holds
    }

    override func reset() {
        super.reset()
        hold?.cancel()
        hold = nil
        start = nil
        travelled = .zero
    }
}

/// Where a track pill would like to sit on its line.
private struct SessionLabelX: LayoutValueKey {
    static let defaultValue: CGFloat = 0
}

/// The track pills of one line, each at the start of its track and pushed right past the pill before it, so that the
/// pills of two short tracks never overlap. A pill that would pass the end of the line moves left, and pushes the
/// pills before it left with it. Only a line with more pills than room cuts them short.
private struct SessionLabelRow: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        var xs: [CGFloat] = []
        var next = bounds.minX
        for (view, size) in zip(subviews, sizes) {
            let x = max(bounds.minX + view[SessionLabelX.self], next)
            xs.append(x)
            next = x + size.width + 4
        }
        // From the end of the line back: each pill ends before the line's end and before the pill after it.
        var limit = bounds.maxX
        for index in xs.indices.reversed() {
            xs[index] = min(xs[index], limit - sizes[index].width)
            limit = xs[index] - 4
        }
        next = bounds.minX
        for (index, view) in subviews.enumerated() {
            let x = max(xs[index], next)
            let width = min(sizes[index].width, bounds.maxX - x)
            view.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading, proposal: ProposedViewSize(width: width, height: sizes[index].height))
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

/// A field where a track's, a part's or a marker's name is typed, in its place on the line.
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
            // A change made in the binding's setter doesn't reach the field while it is being typed in, so the capital
            // comes in a second change.
            .onChange(of: state.editing?.text) { old, typed in
                guard let typed else { return }
                let text = RecordingText.capitalized(typed, after: old ?? "")
                if text != typed { state.editing?.text = text }
            }
            .accessibilityIdentifier("session-name")
    }

    private func commit() {
        guard let editing = state.editing else { return }
        state.editing = nil
        if let marker = editing.marker {
            state.studio.nameMarker(marker, editing.text)
        } else {
            state.studio.setName(editing.text, at: editing.time, track: editing.track)
        }
    }
}

/// A handle at an end of an enabled part: a slide moves the end, across lines too, in steps of a quarter second, and
/// comes to rest at a silent quarter second near the finger. The part shows where it will end while the finger is
/// down, and the loupe shows the quarter seconds around the end.
private struct SessionHandle: View {
    let state: SessionState
    let snapshot: SessionSnapshot
    let region: ClosedRange<Double>
    let start: Bool
    var atSplit = false

    private var edge: Double { start ? region.lowerBound : region.upperBound }

    var body: some View {
        let active = state.drag?.region == region && state.drag?.start == start
        let time = active ? state.drag?.time ?? edge : edge
        let x = state.x(edge, line: state.line(of: edge, end: !start))
        SessionHandleShape(color: Color(Theme.honey), active: active, barHeight: state.barHeight, start: start, time: timeText(time),
                           flipped: SessionHandleShape.flips(start: start, x: x, lineWidth: state.lineWidth), atSplit: atSplit && !active)
            .gesture(SessionHoldDrag(origin: state.origin) { phase, location in
                switch phase {
                case .began: state.pickUpEdge(region, start: start, at: location)
                case .changed: state.slideEdge(to: location, snapshot: snapshot)
                case .ended: state.dropEdge()
                case .cancelled: state.drag = nil
                }
            })
            .accessibilityLabel(start ? "Start of the enabled part" : "End of the enabled part")
    }
}

/// The look of a handle: a line down the bars and a dot on the line under them, with the handle's time in the
/// session in small type at the top of the line, on the side of the part that it ends.
private struct SessionHandleShape: View {
    let color: Color
    let active: Bool
    let barHeight: CGFloat
    /// A handle at the start of a part has its time on the right of the line, and one at the end on the left.
    let start: Bool
    let time: String
    /// The time sits on the other side, where it would pass the end or the start of the line.
    var flipped = false
    /// Another handle is at the same time, so each one stays on the side of its part, where a finger can tell them apart.
    var atSplit = false

    /// How far the middle of a handle at a split is from the split.
    static func shift(start: Bool) -> CGFloat { start ? 18 : -18 }

    /// Room for a time like 12:34 beside the line.
    static let timeRoom: CGFloat = 36

    /// Whether a handle at `x` on its line has its time on the other side, so the time stays inside the line.
    static func flips(start: Bool, x: CGFloat, lineWidth: CGFloat) -> Bool {
        start ? x + timeRoom > SessionState.inset + lineWidth : x - timeRoom < SessionState.inset
    }

    var body: some View {
        // Back towards the split: the line right beside it, and the dot where it clears the other handle's.
        let line: CGFloat = atSplit ? (start ? -16 : 16) : 0, dot: CGFloat = atSplit ? (start ? -9.5 : 9.5) : 0
        ZStack {
            Capsule()
                .fill(color)
                .frame(width: 2, height: barHeight + 6)
                .offset(x: line, y: -(barHeight + 6) / 2)
            Circle()
                .fill(color)
                .frame(width: active ? 20 : 15, height: active ? 20 : 15)
                .overlay(Circle().strokeBorder(Theme.background, lineWidth: 2))
                .shadow(color: Theme.shadow, radius: 2, y: 1)
                .offset(x: dot)
        }
        .frame(width: 36, height: 40)
        .contentShape(Rectangle())
        .overlay {
            Text(time)
                .monospacedDigit()
                .themeFont(9, .bold)
                .foregroundStyle(Theme.ink.opacity(0.75))
                .padding(.horizontal, 3)
                .background(Theme.background.opacity(0.75), in: .capsule)
                .fixedSize()
                // A frame of no width on the line, with the text running from it into the part.
                .frame(width: 0, alignment: start != flipped ? .leading : .trailing)
                .offset(x: line + (start != flipped ? 3 : -3), y: -(barHeight + 6) + 6)
                .allowsHitTesting(false)
        }
    }
}

/// A handle at an end of the range, which a hold and a slide move across lines.
private struct SessionRangeHandle: View {
    let state: SessionState
    let snapshot: SessionSnapshot
    let start: Bool

    var body: some View {
        let edge = start ? state.range?.lowerBound : state.range?.upperBound
        let time = state.rangeDrag?.start == start ? state.rangeDrag?.time ?? edge : edge
        let x = edge.map { state.x($0, line: state.line(of: $0, end: !start)) } ?? SessionState.inset
        SessionHandleShape(color: Theme.ink, active: state.rangeDrag?.start == start, barHeight: state.barHeight, start: start,
                           time: time.map(timeText) ?? "",
                           flipped: SessionHandleShape.flips(start: start, x: x, lineWidth: state.lineWidth))
            .gesture(SessionHoldDrag(origin: state.origin) { phase, location in
                switch phase {
                case .began: state.pickUpRangeEnd(start: start, at: location)
                case .changed: state.slideRangeEnd(to: location, snapshot: snapshot)
                case .ended: state.dropRangeEnd()
                case .cancelled: state.rangeDrag = nil
                }
            })
            .accessibilityLabel(start ? "Start of the range" : "End of the range")
            .accessibilityIdentifier(start ? "session-range-start" : "session-range-end")
    }
}

/// The loupe: twenty seconds of quarter-second cells around the edge that a handle moved, coloured by kind, with the
/// enabled time behind them. A slide across it moves the edge a quarter second at a time.
private struct SessionLoupeCard: View {
    let state: SessionState
    let snapshot: SessionSnapshot
    /// The edge's time when the slide on the loupe started.
    @State private var slideStart: Double?

    static let cells = 80

    /// The edge that the loupe shows, where it is now, and the part it belongs to (nil for the range).
    private var target: (start: Bool, time: Double, region: ClosedRange<Double>?)? {
        switch state.loupe {
        case let .part(start, time):
            if let drag = state.drag, drag.start == start { return (start, drag.time, drag.region) }
            let region = snapshot.regions.min { a, b in
                abs((start ? a.lowerBound : a.upperBound) - time) < abs((start ? b.lowerBound : b.upperBound) - time)
            }
            guard let region, abs((start ? region.lowerBound : region.upperBound) - time) < 0.3 else { return nil }
            return (start, start ? region.lowerBound : region.upperBound, region)
        case let .range(start):
            guard let range = state.shownRange else { return nil }
            let time = state.rangeDrag.map(\.time) ?? (start ? range.lowerBound : range.upperBound)
            return (start, time, nil)
        case nil:
            return nil
        }
    }

    var body: some View {
        if let target {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(target.start ? "Start" : "End")
                        .themeFont(13, .semibold)
                        .foregroundStyle(Theme.ink)
                    Text(RecordingText.quarters(target.time))
                        .monospacedDigit()
                        .themeFont(13, .semibold)
                        .foregroundStyle(Theme.muted)
                    Spacer(minLength: 0)
                    Button {
                        Haptics.tap()
                        state.loupe = nil
                    } label: {
                        Image(systemName: "xmark")
                            .symbolFont(12, .bold)
                            .foregroundStyle(Theme.muted)
                            .frame(width: 28, height: 28)
                            .background(Theme.fill, in: .circle)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close loupe")
                    .accessibilityIdentifier("session-loupe-close")
                }
                Canvas { context, size in draw(&context, size: size, center: target.time) }
                    .frame(height: 60)
                    .contentShape(Rectangle())
                    .gesture(slide(target, width: max(1, state.width - 44)))
                    .accessibilityElement()
                    .accessibilityLabel(target.start ? "Start" : "End")
                    .accessibilityValue(RecordingText.quarters(target.time))
                    .accessibilityAdjustableAction { direction in
                        let step = direction == .increment ? RecordingAnalysis.cell : -RecordingAnalysis.cell
                        commit(target, to: target.time + step)
                    }
            }
            .padding(12)
            .background(Theme.card, in: .rect(cornerRadius: 20, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.cardLine, lineWidth: 1) }
            .shadow(color: Theme.shadow, radius: 12, y: 4)
            .accessibilityIdentifier("session-loupe")
        }
    }

    private func draw(_ context: inout GraphicsContext, size: CGSize, center: Double) {
        let cell = RecordingAnalysis.cell
        let count = Self.cells
        let width = size.width / CGFloat(count)
        let ruler: CGFloat = 12
        let height = size.height - ruler
        let low = center - Double(count / 2) * cell, high = low + Double(count) * cell
        // Columns before the recording's start are left empty.
        let first = max(0, Int((-low / cell).rounded(.up)))
        let levels = first < count ? state.studio.peaks(lane: nil, columns: count - first, in: (low + Double(first) * cell) ... high) : []
        let change = state.drag?.change
        let range = state.shownRange
        let enabled = { (t: Double) -> Bool in
            if let range, case .range = state.loupe { return range.contains(t) }
            if let change, change.range.contains(t) { return change.enabled }
            return snapshot.enabled(at: t)
        }
        for i in first ..< count {
            let t = low + Double(i) * cell
            let mid = t + cell / 2
            guard mid < snapshot.duration else { break }
            let x = CGFloat(i) * width
            if enabled(mid) {
                context.fill(Path(CGRect(x: x, y: 0, width: width + 0.3, height: height)), with: .color(Theme.honeyTint))
            }
            let level = i - first < levels.count ? CGFloat(max(0, levels[i - first])) : 0
            let bar = max(1, level * (height - 4) * 0.5)
            context.fill(Path(roundedRect: CGRect(x: x + 0.6, y: height / 2 - bar, width: max(1, width - 1.2), height: bar * 2), cornerRadius: 1),
                         with: .color(snapshot.kind(at: mid).color))
        }
        context.fill(Path(CGRect(x: size.width / 2 - 1, y: 0, width: 2, height: height)), with: .color(Color(Theme.honey)))
        // A tick each second along the bottom, longer at every fifth, with its time.
        var second = Int(low.rounded(.up))
        while Double(second) <= high {
            let x = CGFloat((Double(second) - low) / (high - low)) * size.width
            if second >= 0 {
                let long = second % 5 == 0
                context.fill(Path(CGRect(x: x - 0.5, y: height, width: 1, height: long ? 5 : 3)), with: .color(Theme.muted.opacity(0.6)))
                if long {
                    let text = context.resolve(Text(timeText(Double(second))).font(Theme.font(9, .bold)).foregroundStyle(Theme.muted.opacity(0.8)))
                    context.draw(text, at: CGPoint(x: min(max(x, 14), size.width - 14), y: size.height), anchor: .bottom)
                }
            }
            second += 1
        }
    }

    /// A slide across the loupe: a quarter second for each cell that the finger crosses, later to the right.
    private func slide(_ target: (start: Bool, time: Double, region: ClosedRange<Double>?), width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                let start = slideStart ?? target.time
                if slideStart == nil { slideStart = start }
                let cellWidth = width / CGFloat(Self.cells)
                let time = SessionState.snap(start + Double(value.translation.width / cellWidth) * RecordingAnalysis.cell)
                let clamped = min(snapshot.duration, max(0, time))
                if let region = target.region {
                    if state.drag?.time != clamped {
                        Haptics.tick()
                        state.drag = SessionDrag(region: region, start: target.start, time: clamped)
                    }
                } else if state.rangeDrag?.time != clamped {
                    Haptics.tick()
                    state.rangeDrag = SessionRangeDrag(start: target.start, time: clamped)
                }
            }
            .onEnded { _ in
                slideStart = nil
                if target.region != nil {
                    let time = state.drag?.time
                    state.drag = nil
                    if let time { commit(target, to: time) }
                } else {
                    let time = state.rangeDrag?.time
                    state.rangeDrag = nil
                    if let time { commit(target, to: time) }
                }
            }
    }

    private func commit(_ target: (start: Bool, time: Double, region: ClosedRange<Double>?), to time: Double) {
        let time = min(snapshot.duration, max(0, SessionState.snap(time)))
        if let region = target.region {
            guard time != (target.start ? region.lowerBound : region.upperBound) else { return }
            state.moveEdge(of: region, start: target.start, to: time)
            state.loupe = .part(start: target.start, time: time)
        } else if let range = state.range {
            let moved = SessionState.moved(range, start: target.start, to: time)
            state.range = moved
            state.loupe = .range(start: abs(moved.lowerBound - time) < 1e-9)
        }
    }
}

/// The whole recording down the right edge, coloured by kind as the lines are, with a frame around the time on
/// screen. A finger on it scrolls the lines to that point.
private struct SessionStrip: View {
    let state: SessionState
    let snapshot: SessionSnapshot

    var body: some View {
        let map = snapshot.map
        let window = state.onScreen
        GeometryReader { space in
            let height = max(1, space.size.height)
            Canvas { context, size in
                guard map.duration > 0 else { return }
                let x = size.width / 2 - 3
                let step: CGFloat = 2
                var y: CGFloat = 0
                while y < size.height {
                    let time = map.time(Double(y / size.height) * map.duration)
                    let color = snapshot.kind(at: time).color
                    context.fill(Path(CGRect(x: x, y: y, width: 6, height: step + 0.3)),
                                 with: .color(snapshot.enabled(at: time) ? color : color.opacity(0.35)))
                    y += step
                }
                let y0 = CGFloat(window.lowerBound / map.duration) * size.height
                let y1 = max(y0 + 6, CGFloat(window.upperBound / map.duration) * size.height)
                context.stroke(Path(roundedRect: CGRect(x: x - 2.5, y: y0, width: 11, height: min(size.height, y1) - y0), cornerRadius: 3),
                               with: .color(Theme.ink.opacity(0.75)), lineWidth: 1.5)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in state.scrollStrip(to: Double(value.location.y / height)) }
            )
        }
        .frame(width: 22)
        .accessibilityElement()
        .accessibilityLabel("Whole recording")
        .accessibilityValue("\(timeText(map.time(window.lowerBound))) to \(timeText(map.time(window.upperBound))) on screen")
        .accessibilityAdjustableAction { direction in
            guard map.duration > 0 else { return }
            let shown = (window.lowerBound + window.upperBound) / 2
            let page = max(state.lineSeconds, window.upperBound - window.lowerBound)
            state.scrollStrip(to: (shown + (direction == .increment ? page : -page)) / map.duration)
        }
        .accessibilityIdentifier("session-strip")
    }
}

/// The playhead across its line, with its time in a pill above the bars that a slide moves.
private struct SessionPlayhead: View {
    let state: SessionState
    let snapshot: SessionSnapshot
    /// How far right of the playhead the finger landed on the pill.
    @State private var grab: CGFloat = 0

    var body: some View {
        let studio = state.studio
        TimelineView(.animation(minimumInterval: 1 / 30, paused: studio.state != .playing)) { _ in
            let time = state.scrub ?? studio.position
            let map = snapshot.map
            let line = state.line(of: time, end: map.shown(time) >= map.duration - 1e-9)
            let x = state.x(time, line: line)
            let top = CGFloat(line) * state.rowHeight
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(Theme.ink)
                    .frame(width: 2, height: state.barHeight + 4)
                    .allowsHitTesting(false)
                    .position(x: x, y: top + state.barTop + state.barHeight / 2)
                // The line over the bars takes a finger too: a slide moves the playhead, and a hold opens its menu. At a split,
                // where the playhead is right after Split part, the lower half is left to the split's handles.
                let reach = nearCut(to: time) == nil ? state.barHeight + 4 : state.barHeight / 2
                Color.clear
                    .frame(width: 22, height: reach)
                    .contentShape(Rectangle())
                    .gesture(SessionHoldDrag(origin: state.origin, holds: false) { phase, location in scrub(phase, location, x: x, overBars: true) })
                    .contextMenu { menu(at: time) } preview: { preview(at: time) }
                    .position(x: x, y: top + state.barTop - 2 + reach / 2)
                    .accessibilityHidden(true)
                Text(timeText(time))
                    .monospacedDigit()
                    .themeFont(11, .heavy)
                    .foregroundStyle(Theme.background)
                    .padding(.horizontal, 6)
                    .frame(height: 18)
                    .background(Theme.ink, in: .capsule)
                    .frame(width: 64, height: 32)
                    .contentShape(Rectangle())
                    .gesture(SessionHoldDrag(origin: state.origin, holds: false) { phase, location in scrub(phase, location, x: x, overBars: false) })
                    .contextMenu { menu(at: time) } preview: { preview(at: time) }
                    .position(x: min(max(x, 30), state.width - 30 - SessionState.strip), y: top + 9)
                    .accessibilityLabel("Playhead, \(timeText(time))")
                    .accessibilityIdentifier("session-playhead")
                    .accessibilityActions { menu(at: time) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// A split within a handle's width of the playhead, on the playhead's line.
    private func nearCut(to time: Double) -> Double? {
        let line = state.line(of: time, end: false), x = state.x(time, line: line)
        return state.studio.partCuts.first { cut in
            state.line(of: cut, end: false) == line && abs(state.x(cut, line: line) - x) <= 9
        }
    }

    /// The part under the playhead, when the playhead can cut it: a quarter second or more from its ends.
    private func splittable(at time: Double) -> RecordingAnalysis.Piece? {
        let cut = StudioSound.cutTime(time), cell = RecordingAnalysis.cell
        return snapshot.parts.first { $0.range.lowerBound + cell <= cut + 1e-9 && cut <= $0.range.upperBound - cell + 1e-9 }
    }

    /// Split part where the playhead is inside a part, Join parts where the playhead is at a cut that Split part made.
    @ViewBuilder
    private func menu(at time: Double) -> some View {
        let studio = state.studio
        let cut = StudioSound.cutTime(time)
        if let near = nearCut(to: time) {
            Button("Join parts", systemImage: "arrow.right.and.line.vertical.and.arrow.left") {
                Haptics.tick()
                studio.joinPart(at: near)
            }
        } else if splittable(at: time) != nil {
            Button("Split part", systemImage: "scissors") {
                Haptics.tick()
                studio.splitPart(at: cut)
            }
        }
    }

    /// The part that the menu changes, above the menu.
    @ViewBuilder
    private func preview(at time: Double) -> some View {
        let cut = StudioSound.cutTime(time)
        if let part = snapshot.parts.first(where: { $0.range.lowerBound <= cut && cut < $0.range.upperBound }) {
            SessionPartPreview(part: part, name: state.studio.partName(part.range)
                ?? StudioSound.markerName(part.range, markers: state.studio.markers))
        } else {
            Text(timeText(time))
                .monospacedDigit()
                .themeFont(15, .heavy)
                .foregroundStyle(Theme.ink)
                .padding(14)
                .background(Theme.card)
        }
    }

    private func scrub(_ phase: SessionHoldDrag.Phase, _ location: CGPoint, x: CGFloat, overBars: Bool) {
        switch phase {
        case .began:
            Haptics.tap()
            grab = location.x - x
            state.scrub = state.studio.position
        case .changed:
            let point = CGPoint(x: location.x - grab, y: location.y)
            state.scrub = overBars ? state.time(at: point) : time(at: point)
        case .ended:
            if let time = state.scrub, time != state.studio.position, !state.pinchedLately { state.studio.seek(to: time) }
            state.scrub = nil
        case .cancelled:
            state.scrub = nil
        }
    }

    /// The time under a finger on the pill, which sits above the bars of its line.
    private func time(at location: CGPoint) -> Double {
        state.time(at: CGPoint(x: location.x, y: location.y + state.barTop))
    }
}
