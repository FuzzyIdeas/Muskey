import Foundation
import Observation

/// The recording screen's engine without a microphone, for UI tests and screenshots (`--mock`). It keeps the clock,
/// the lanes, the takes and the list as `LiveRecordingStudio` does, and makes up the sound: talk, pauses, noise and a
/// song-like level with a beat at 92 BPM, different for each lane, with what the classifier would hear in it
/// (MockRecordingStudio+Sound.swift).
///
/// `--studio=<state>` opens the mock in a state for screenshots: `recording` (a new recording, recording),
/// `paused` (a 1:42 first take, paused at 0:52), `lanes` (a first take and two overdubs), `takes` (three takes over a
/// loop), `tuner` (paused with an A held 6 cents flat), `clip` (recording, clipping), `empty` (no recordings), `kinds`
/// (the paused first take with a part of speech kept and the last part of music left out), `session-saved` (the long
/// session, saved with its album, with changes since). `--hearing=speech` holds
/// the kind heard now on one kind.
@MainActor @Observable
final class MockRecordingStudio: RecordingStudio {
    /// The mock has no engine.
    var engineRunning: Bool { false }
    private(set) var recordingID: String?
    private(set) var name = "Recording 5"
    private(set) var state: StudioState = .paused {
        didSet {
            guard state != oldValue else { return }
            silenceStop.reset()
            if state == .recording || state == .preRoll { stoppedBySilence = false }
        }
    }
    var mode: StudioMode = .overdub
    private(set) var lanes: [StudioLane] = []
    var selectedLane: UUID?
    private(set) var takes: [StudioTakes] = []
    var loop: ClosedRange<TimeInterval>?
    private(set) var key: String?
    private(set) var bpm: Double?
    /// Set by the sound kinds' edits too (MockRecordingStudio+Sound.swift).
    var unsaved = false
    var hasSave = false
    private(set) var failure: StudioFailure?
    var trim: ClosedRange<TimeInterval>?
    private(set) var recordings: [StudioRecording] = []
    let inputs = [StudioInput(id: "mic", name: "iPhone Microphone"), StudioInput(id: "airpods", name: "AirPods Pro")]
    var input: String?
    var gain: Float = 0
    var monitor = false
    private(set) var canMonitor = false
    var voiceIsolation = false
    var preRoll: TimeInterval = 2
    var stereo = true
    /// The iPhone's microphones record in stereo, as on iPhones that support it, and AirPods in mono.
    var canRecordStereo: Bool { input != "airpods" && !voiceIsolation }
    /// What each lane keeps or leaves out on top of what was heard, as the taps and edge drags left it.
    var laneEdits: [UUID: [RecordingAnalysis.Edit]] = [:]
    /// The recording's sensitivity, kept for the next recording.
    var tuning = RecordingSensitivity()
    private(set) var hearing: SoundKind?
    private(set) var marks: [SoundKind: Double] = [:]
    private(set) var stoppedBySilence = false
    @ObservationIgnored private var silenceStop = SilenceStop()
    /// The seconds of silence that stop a recording, shorter in the tests.
    var silenceLimit: TimeInterval {
        get { silenceStop.limit }
        set { silenceStop.limit = newValue }
    }
    private(set) var markers: [StudioMarker] = []
    /// The album that the mock's Export made.
    var mockAlbum: SessionAlbum?
    /// The kinds kept whole, the Joins and the names of a long recording (MockRecordingStudio+Session.swift).
    var kindsKept: [SoundKind]?
    var joins: [ClosedRange<Double>] = []
    var splits: [Double] = []
    var cuts: [Double] = []
    var names: [ProjectName] = []
    /// How far listening for the long session's instruments got (MockRecordingStudio+Instruments.swift).
    var instrumentListening: InstrumentListening = .idle
    @ObservationIgnored weak var macs: MacService?
    /// What `play(only:from:)` and `playKept(from:)` play: sorted ranges, the kept parts that change with the edits and
    /// the loop, and whether they play over and over.
    @ObservationIgnored var rangePlay: (ranges: [ClosedRange<Double>], kept: Bool, repeats: Bool)?

    // The clock: the playhead was at `anchor` when `since` was.
    @ObservationIgnored var anchor: TimeInterval = 0
    @ObservationIgnored private var since = Date()
    @ObservationIgnored private var storedDuration: TimeInterval = 0
    /// The lane being recorded and where its recording started.
    @ObservationIgnored private(set) var active: (lane: UUID, from: TimeInterval, takes: UUID?)?
    /// Which made-up sound each lane has, and where in the recording that sound starts.
    @ObservationIgnored private(set) var seeds: [UUID: Double] = [:]
    @ObservationIgnored private(set) var origins: [UUID: TimeInterval] = [:]
    @ObservationIgnored private var deletedLane: (lane: StudioLane, index: Int)?
    @ObservationIgnored private var deletedRecording: (recording: StudioRecording, index: Int)?
    /// The recordings that played since the mock started, which lose their New badge.
    @ObservationIgnored private var played: Set<String> = []
    @ObservationIgnored private(set) var heldNote = false
    @ObservationIgnored private var clips = false
    @ObservationIgnored private var tick: Task<Void, Never>?
    @ObservationIgnored private var listening: Task<Void, Never>?

    static let bpmBeat = 60.0 / 92

    init(scenario: String? = ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--studio=") }.map { String($0.dropFirst(9)) }) {
        recordings = Self.sampleRecordings()
        switch scenario {
        case "empty":
            recordings = []
        case "paused", "tuner", "kinds":
            openSample(length: 102)
            anchor = 52
            heldNote = scenario == "tuner"
            if scenario == "kinds", let lane = lanes.first?.id {
                // The speech between two parts of the song kept, and the last part of the song left out.
                togglePart(of: lane, at: 58.5)
                togglePart(of: lane, at: 95)
                unsaved = false
            }
        case "lanes":
            openSample(length: 102)
            addLane("Overdub 1", 24 ... 68, seed: 3)
            addLane("Overdub 2", 52 ... 96, seed: 5)
            selectedLane = lanes[1].id
            anchor = 61
        case "takes":
            openSample(length: 102)
            let lane = addLane("Overdub 1", 22 ... 36, seed: 4)
            loop = 22 ... 36
            takes = [StudioTakes(id: UUID(), lane: lane, range: 22 ... 36, count: 4, chosen: 2)]
            anchor = 30
        case "recording", "clip":
            newRecording()
            clips = scenario == "clip"
            record()
        case "session", "session-saved", "session-reviewed":
            // A long session, waiting at the top of the list: jams with talk, noise and silence between them, and a
            // marker at three of the jams.
            recordings.insert(Self.sessionRow, at: 0)
            openSession()
            // `session-saved`: saved with its album of the jams before, with changes since, for Save changes.
            if scenario != "session" {
                let jams = exportRows().filter(\.on)
                mockAlbum = SessionAlbum(name: Self.sessionRow.name, folder: "Sessions/\(Self.sessionRow.name)",
                                         sleeve: SessionSleeve(style: .stripes, seed: 0),
                                         tracks: jams.map { SessionAlbumTrack(file: "\($0.name).m4a", name: $0.name, parts: $0.parts) }, exported: Date())
                hasSave = true
                unsaved = scenario == "session-saved"
                // `session-reviewed`: saved, with nothing changed since.
                if !unsaved, let i = recordings.firstIndex(where: { $0.id == Self.sessionRow.id }) {
                    recordings[i].unsaved = false
                    recordings[i].file = FileManager.default.temporaryDirectory.appendingPathComponent("\(Self.sessionRow.name).m4a")
                }
            }
        case "markers":
            // Three markers on a paused recording, for the ticks and the long press that removes one.
            openSample(length: 102)
            markers = [18, 47.5, 81].map { StudioMarker(id: UUID(), time: $0) }
            anchor = 30
        default:
            break
        }
        listen()
    }

    /// The kind heard now and its marks, four times a second, as the classifier's windows come in.
    private func listen() {
        listening = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self else { return }
                let heard = heardNow()
                if heard.kind != hearing { hearing = heard.kind }
                if heard.marks != marks { marks = heard.marks }
                if state == .recording, silenceStop.heard(hearing, at: ProcessInfo.processInfo.systemUptime) {
                    pause()
                    stoppedBySilence = true
                }
            }
        }
    }

    // MARK: Live values

    var position: TimeInterval {
        switch state {
        case .paused: anchor
        case .preRoll, .recording, .playing: anchor + Date().timeIntervalSince(since)
        }
    }

    var duration: TimeInterval { state == .recording ? max(storedDuration, position) : storedDuration }

    var level: Float {
        switch state {
        case .recording, .preRoll, .playing: Float(Self.amplitude(position, seed: 1))
        case .paused: heldNote ? 0.42 : 0.08
        }
    }

    /// Left and right a little apart, as a sound to one side of the iPhone.
    var channelLevels: [Float] {
        let level = level
        guard stereo, canRecordStereo, state != .playing else { return [level] }
        let t = Date().timeIntervalSinceReferenceDate
        return [level, max(0, level * Float(0.82 + 0.1 * sin(t * 1.7)))]
    }

    var clipping: Bool { clips && state == .recording && Int(position * 2) % 3 == 0 }

    var bands: [Float] {
        let t = Date().timeIntervalSinceReferenceDate, level = Double(level)
        return (0 ..< 16).map { band in
            let low = 1 - Double(band) / 20
            return Float(max(0, min(1, level * low * (0.7 + 0.3 * sin(t * (3 + Double(band)) + Double(band))))))
        }
    }

    var tuner: TunerReading? {
        guard state == .paused, heldNote else { return nil }
        return TunerReading(note: "A", octave: 3, cents: -6, frequency: 219.2)
    }

    func peaks(lane: UUID?, columns: Int, in range: ClosedRange<TimeInterval>) -> [Float] {
        guard columns > 0 else { return [] }
        let end = duration, step = (range.upperBound - range.lowerBound) / Double(columns)
        let shown = lane.map { id in lanes.filter { $0.id == id } } ?? lanes
        return (0 ..< columns).map { c in
            let t = range.lowerBound + (Double(c) + 0.5) * step
            if t > end { return -1 }
            var peak = 0.0
            for lane in shown where spans(of: lane).contains(where: { $0.contains(t) }) {
                peak = max(peak, sound(of: lane.id, at: t) * Double(min(1, lane.volume)))
            }
            return Float(peak)
        }
    }

    /// The lane's spans, with the one being recorded grown to the playhead.
    func spans(of lane: StudioLane) -> [ClosedRange<TimeInterval>] {
        guard let active, active.lane == lane.id, state == .recording else { return lane.spans }
        return lane.spans + [active.from ... max(active.from, position)]
    }

    // MARK: Transport

    func newRecording() {
        close()
        stoppedBySilence = false
        recordingID = UUID().uuidString
        name = "Recording \(recordings.count + 1)"
        lanes = []
        takes = []
        markers = []
        loop = nil
        trim = nil
        key = nil
        bpm = nil
        anchor = 0
        storedDuration = 0
        selectedLane = nil
        laneEdits = [:]
        unsaved = true
    }

    /// The long session of `--studio=session`, with its lane, its markers and its key.
    private func openSession() {
        lanes = []
        takes = []
        laneEdits = [:]
        recordingID = Self.sessionRow.id
        name = Self.sessionRow.name
        key = Self.sessionRow.key
        bpm = Self.sessionRow.bpm
        storedDuration = Self.sessionRow.duration
        addLane("First take", 0 ... Self.sessionRow.duration, seed: 7, fresh: false)
        let marks: [(TimeInterval, String?)] = [(62, nil), (522, "Slow blues"), (1102, nil)]
        markers = marks.map { StudioMarker(id: UUID(), time: $0.0, name: $0.1) }
        instrumentListening = Self.instrumentsScenario
        anchor = 0
        unsaved = false
    }

    static let sessionRow = StudioRecording(id: "mock-session", name: "Monday session", key: "Am", bpm: 92, duration: 3120, date: Date(),
                                            unsaved: true, file: nil, peaks: rowPeaks(seed: 7), parts: 9, markers: 3)

    func load(_ id: String) async throws {
        try await open(id)
    }

    func open(_ id: String) async throws {
        guard let recording = recordings.first(where: { $0.id == id }) else { return }
        close()
        stoppedBySilence = false
        if id == Self.sessionRow.id {
            markers = []
            openSession()
            return
        }
        markers = []
        openSample(length: recording.duration)
        recordingID = id
        name = recording.name
        key = recording.key
        bpm = recording.bpm
        unsaved = recording.unsaved
        anchor = 0
    }

    func record() {
        if MockServices.failing.contains("record") {
            failure = .noInput
            return
        }
        if MockServices.failing.contains("mic-denied") {
            failure = .microphoneDenied
            return
        }
        finishPass()
        let start = loop?.lowerBound ?? position
        let atEnd = start >= storedDuration - 0.05
        var lane: UUID
        if lanes.isEmpty {
            lane = addLane("First take", nil, seed: 1)
        } else if atEnd {
            lane = selectedLane ?? lanes[0].id
        } else if mode == .overdub {
            lane = addLane("Overdub \(lanes.count)", nil, seed: Double(lanes.count + 2))
        } else {
            lane = selectedLane ?? lanes[0].id
        }
        if origins[lane] == nil { origins[lane] = start }
        var group: UUID?
        if let loop {
            let takes = StudioTakes(id: UUID(), lane: lane, range: loop, count: 1, chosen: 0)
            self.takes.append(takes)
            group = takes.id
        }
        active = (lane, start, group)
        unsaved = true
        let pre = !atEnd && preRoll > 0 ? min(preRoll, start) : 0
        anchor = start - pre
        since = Date()
        state = pre > 0 ? .preRoll : .recording
        if pre > 0 {
            tick = Task { [weak self] in
                try? await Task.sleep(for: .seconds(pre))
                guard let self, !Task.isCancelled, state == .preRoll else { return }
                anchor = start
                since = Date()
                state = .recording
                watchLoop()
            }
        } else {
            watchLoop()
        }
        // The key and tempo come in after a few bars.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, state == .recording, key == nil else { return }
            key = "Am"
            bpm = 92
            if name.hasPrefix("Recording") { name = "A minor · 92 BPM" }
        }
    }

    /// With a loop, each pass that reaches its end becomes a take and the next one starts at its beginning.
    private func watchLoop() {
        guard let loop else { return }
        tick = Task { [weak self] in
            while let self, !Task.isCancelled, state == .recording {
                try? await Task.sleep(for: .milliseconds(50))
                guard position >= loop.upperBound else { continue }
                finishPass()
                if let group = active?.takes, let i = takes.firstIndex(where: { $0.id == group }) {
                    takes[i].count += 1
                    takes[i].chosen = takes[i].count - 1
                }
                anchor = loop.lowerBound
                since = Date()
            }
        }
    }

    /// Writes the pass that was recorded into its lane.
    private func finishPass() {
        guard let active, state == .recording, let i = lanes.firstIndex(where: { $0.id == active.lane }) else { return }
        let end = loop.map { min(position, $0.upperBound) } ?? position
        guard end > active.from else { return }
        let span = active.from ... end
        lanes[i].spans = merge(lanes[i].spans + [span])
        lanes[i].fresh = merge(lanes[i].fresh + [span])
        storedDuration = max(storedDuration, end)
    }

    func pause() {
        tick?.cancel()
        rangePlay = nil
        let now = position
        finishPass()
        active = nil
        anchor = loop.map { min(now, $0.upperBound) } ?? min(now, max(storedDuration, now))
        state = .paused
    }

    func play() {
        finishPass()
        active = nil
        rangePlay = nil
        if anchor >= storedDuration - 0.05 { anchor = loop?.lowerBound ?? 0 }
        startPlaying()
    }

    /// Runs the clock from the playhead, skipping what `rangePlay` leaves out, with the kept parts as they are now.
    func startPlaying() {
        tick?.cancel()
        since = Date()
        state = .playing
        markPlayed()
        tick = Task { [weak self] in
            while let self, !Task.isCancelled, state == .playing {
                try? await Task.sleep(for: .milliseconds(50))
                if var play = rangePlay {
                    if play.kept {
                        let now = StudioSound.keptPlay(kept: self.kept, loop: loop)
                        play.ranges = now.ranges.filter { $0.upperBound > $0.lowerBound }
                        play.repeats = now.repeats
                        rangePlay = play
                    }
                    let now = position
                    if let next = play.ranges.first(where: { now < $0.upperBound }) {
                        if now < next.lowerBound {
                            anchor = next.lowerBound
                            since = Date()
                        }
                    } else if play.repeats, let first = play.ranges.first {
                        anchor = first.lowerBound
                        since = Date()
                    } else {
                        anchor = play.ranges.last?.upperBound ?? now
                        rangePlay = nil
                        state = .paused
                    }
                } else if let loop, position >= loop.upperBound {
                    anchor = loop.lowerBound
                    since = Date()
                } else if position >= storedDuration {
                    anchor = storedDuration
                    state = .paused
                }
            }
        }
    }

    func seek(to time: TimeInterval) {
        anchor = max(0, min(storedDuration, time))
        since = Date()
    }

    func chooseTake(_ group: UUID, _ index: Int) {
        guard let i = takes.firstIndex(where: { $0.id == group }), index < takes[i].count else { return }
        takes[i].chosen = index
        unsaved = true
    }

    func setVolume(_ volume: Float, of lane: UUID) {
        guard let i = lanes.firstIndex(where: { $0.id == lane }) else { return }
        lanes[i].volume = max(0, min(1.5, volume))
        unsaved = true
    }

    func deleteLane(_ lane: UUID) {
        guard let i = lanes.firstIndex(where: { $0.id == lane }) else { return }
        deletedLane = (lanes[i], i)
        lanes.remove(at: i)
        takes.removeAll { $0.lane == lane }
        if selectedLane == lane { selectedLane = lanes.first?.id }
        storedDuration = lanes.flatMap(\.spans).map(\.upperBound).max() ?? 0
        unsaved = true
    }

    func undoDeleteLane() {
        guard let deletedLane else { return }
        lanes.insert(deletedLane.lane, at: min(deletedLane.index, lanes.count))
        storedDuration = max(storedDuration, deletedLane.lane.spans.map(\.upperBound).max() ?? 0)
        self.deletedLane = nil
    }

    func dismissFailure() { failure = nil }

    @discardableResult
    func addMarker(at time: TimeInterval) -> StudioMarker? {
        guard recordingID != nil, time >= 0, !markers.contains(where: { abs($0.time - time) < 0.25 }) else { return nil }
        let marker = StudioMarker(id: UUID(), time: time)
        markers = (markers + [marker]).sorted { $0.time < $1.time }
        unsaved = true
        return marker
    }

    func removeMarker(_ id: UUID) {
        guard markers.contains(where: { $0.id == id }) else { return }
        markers.removeAll { $0.id == id }
        unsaved = true
    }

    func nameMarker(_ id: UUID, _ name: String) {
        guard let index = markers.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        markers[index].name = trimmed.isEmpty ? nil : trimmed
        unsaved = true
    }

    // MARK: Saving

    func autoTrim() -> ClosedRange<TimeInterval>? {
        guard storedDuration > 1 else { return nil }
        return 0.4 ... max(0.5, storedDuration - 0.8)
    }

    func save(name: String) async throws -> URL {
        if MockServices.failing.contains("save") {
            failure = .saveFailed("The file couldn't be written")
            throw CocoaError(.fileWriteUnknown)
        }
        pause()
        self.name = name
        unsaved = false
        hasSave = true
        for i in lanes.indices { lanes[i].fresh = [] }
        takes = []
        let file = Library.folder.appendingPathComponent("Recordings/\(name).m4a")
        let id = recordingID ?? UUID().uuidString
        // Only the kept parts are saved, or the whole trim when no lane keeps a part.
        let kept = kept
        let length = kept.isEmpty ? trim.map { $0.upperBound - $0.lowerBound } ?? storedDuration : kept.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
        let saved = StudioRecording(id: id, name: name, key: key, bpm: bpm, duration: length,
                                    date: Date(), unsaved: false, file: file, peaks: Self.rowPeaks(seed: 1), isNew: isNew(id))
        recordings.removeAll { $0.id == id }
        recordings.insert(saved, at: 0)
        recordingID = id
        return file
    }

    /// The first playback takes the open recording's New badge away, as in the live studio.
    private func markPlayed() {
        guard let id = recordingID else { return }
        played.insert(id)
        if let index = recordings.firstIndex(where: { $0.id == id }), recordings[index].isNew { recordings[index].isNew = false }
    }

    /// A row written again after Save or Close keeps the badge of the row that it replaces, and a new recording has
    /// one until it plays.
    private func isNew(_ id: String) -> Bool {
        !played.contains(id) && (recordings.first { $0.id == id }?.isNew ?? true)
    }

    func discard() {
        pause()
        if let id = recordingID, recordings.first(where: { $0.id == id })?.file == nil { recordings.removeAll { $0.id == id } }
        recordingID = nil
        lanes = []
        takes = []
        markers = []
        laneEdits = [:]
        storedDuration = 0
        anchor = 0
        unsaved = false
    }

    func close() {
        pause()
        guard let id = recordingID, unsaved, !lanes.isEmpty else { return }
        // An unsaved recording stays as a draft.
        if let i = recordings.firstIndex(where: { $0.id == id }) {
            recordings[i].unsaved = true
        } else {
            recordings.insert(StudioRecording(id: id, name: name, key: key, bpm: bpm, duration: storedDuration, date: Date(), unsaved: true,
                                              file: nil, peaks: Self.rowPeaks(seed: 2), isNew: isNew(id)), at: 0)
        }
    }

    // MARK: The list

    func delete(_ id: String) {
        guard let i = recordings.firstIndex(where: { $0.id == id }) else { return }
        deletedRecording = (recordings[i], i)
        recordings.remove(at: i)
        if recordingID == id { discard() }
    }

    func undoDelete() {
        guard let deletedRecording else { return }
        recordings.insert(deletedRecording.recording, at: min(deletedRecording.index, recordings.count))
        self.deletedRecording = nil
    }

    // MARK: Made-up sound

    private func openSample(length: TimeInterval) {
        recordingID = recordings.first?.id
        name = recordings.first?.name ?? "Recording 4"
        key = "Am"
        bpm = 92
        lanes = []
        takes = []
        laneEdits = [:]
        storedDuration = length
        addLane("First take", 0 ... length, seed: 1, fresh: false)
        unsaved = false
    }

    @discardableResult
    private func addLane(_ name: String, _ span: ClosedRange<TimeInterval>?, seed: Double, fresh: Bool = true) -> UUID {
        let id = UUID()
        seeds[id] = seed
        if let span { origins[id] = span.lowerBound }
        lanes.append(StudioLane(id: id, name: name, volume: 1, spans: span.map { [$0] } ?? [], fresh: fresh ? span.map { [$0] } ?? [] : []))
        if selectedLane == nil { selectedLane = id }
        if let span { storedDuration = max(storedDuration, span.upperBound) }
        return id
    }

    func merge(_ spans: [ClosedRange<TimeInterval>]) -> [ClosedRange<TimeInterval>] {
        var out: [ClosedRange<TimeInterval>] = []
        for span in spans.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = out.last, span.lowerBound <= last.upperBound + 0.01 {
                out[out.count - 1] = last.lowerBound ... max(last.upperBound, span.upperBound)
            } else {
                out.append(span)
            }
        }
        return out
    }

    /// A level that rises and falls by sections, with a hit on every beat.
    static func amplitude(_ t: TimeInterval, seed: Double) -> Double {
        let section = 0.55 + 0.35 * pow(sin(t / 9 + seed), 2)
        let beat = exp(-(t.truncatingRemainder(dividingBy: bpmBeat)) / 0.09)
        let wobble = 0.16 * sin(t * 17.3 + seed * 3) * sin(t * 5.1)
        return min(1, max(0.05, section * (0.42 + 0.42 * beat) + wobble))
    }

    static func rowPeaks(seed: Double) -> [Float] { (0 ..< 48).map { Float(amplitude(Double($0) * 2.1, seed: seed)) } }

    static func sampleRecordings() -> [StudioRecording] {
        let folder = Library.folder.appendingPathComponent("Recordings")
        let day = 86400.0, now = Date()
        return [
            // The newest one hasn't played yet, for the New badge on the Recordings box.
            StudioRecording(id: "mock-4", name: "Recording 4", key: "Am", bpm: 92, duration: 102, date: now.addingTimeInterval(-3600), unsaved: false,
                            file: folder.appendingPathComponent("Recording 4.m4a"), peaks: rowPeaks(seed: 1), isNew: true),
            StudioRecording(id: "mock-3", name: "Hallway chords", key: "D", bpm: 104, duration: 134, date: now.addingTimeInterval(-3 * 3600), unsaved: false,
                            file: folder.appendingPathComponent("Hallway chords.m4a"), peaks: rowPeaks(seed: 2)),
            StudioRecording(id: "mock-2", name: "Bridge idea", key: "F#m", bpm: 76, duration: 48, date: now.addingTimeInterval(-3 * day), unsaved: true,
                            file: nil, peaks: rowPeaks(seed: 3)),
            StudioRecording(id: "file:Voice memo.m4a", name: "Voice memo", key: "C", bpm: 120, duration: 185, date: now.addingTimeInterval(-5 * day), unsaved: false,
                            file: folder.appendingPathComponent("Voice memo.m4a"), peaks: rowPeaks(seed: 5)),
        ]
    }
}
