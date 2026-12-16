import Foundation

// The contract of the recording screen (Record on the songs face). The engine side (`LiveRecordingStudio` in Engine/)
// records the microphone into lanes, plays them back, mixes and saves them. The screen (App/UI/Recording/) and the
// Live Activity read and drive it through this protocol only, and `MockRecordingStudio` (App/Mocks/) stands in for
// it in UI tests and screenshots.

/// What the transport does at the moment.
enum StudioState: Equatable, Sendable {
    /// Nothing plays or records. The microphone stays open while the screen is up, for the level, the dots and the
    /// tuner.
    case paused
    /// The part before the playhead plays before recording starts (the Pre-roll setting).
    case preRoll
    case recording
    case playing
}

/// How a recording that starts inside earlier audio treats what was there.
enum StudioMode: String, Codable, Sendable {
    /// A new lane over the earlier audio, which stays and plays along.
    case overdub
    /// The selected lane is recorded over from the playhead for as long as the recording lasts. The other lanes play
    /// along.
    case replace
}

/// One lane of a recording: the first take, or one overdub.
struct StudioLane: Identifiable, Equatable, Sendable {
    let id: UUID
    /// "First take", "Overdub 1", "Overdub 2"…
    var name: String
    /// 0…1.5, 1 by default.
    var volume: Float
    /// Where the lane has audio, in seconds from the start of the recording, sorted.
    var spans: [ClosedRange<TimeInterval>]
    /// The parts recorded since the recording was opened in the screen, drawn in red on the waveform.
    var fresh: [ClosedRange<TimeInterval>]
}

/// Takes recorded over a loop. One of them plays; the others stay until Save, which drops them.
struct StudioTakes: Identifiable, Equatable, Sendable {
    let id: UUID
    /// The lane that the takes belong to: a new lane for Overdub, the selected lane for Replace.
    let lane: UUID
    var range: ClosedRange<TimeInterval>
    var count: Int
    /// 0-based index of the take that plays.
    var chosen: Int
}

/// A point in the recording that the Mark button dropped while it recorded or played: a thin tick with its number on
/// the waveform. Markers are kept in the project (project.json), in the recording's time, sorted, so that the recording
/// can later be split into parts at them.
struct StudioMarker: Identifiable, Equatable, Sendable {
    let id: UUID
    /// Seconds from the start of the recording.
    var time: TimeInterval
    /// The name given to it, nil for a marker known by its number. A part with no name shows the name of the first
    /// named marker in it.
    var name: String? = nil
}

/// A track of a long recording: a kept part, or the kept parts that Join made into one track, which play and save one
/// after the other without the time between them.
struct StudioTrack: Identifiable, Equatable, Sendable {
    var id: Double { range.lowerBound }
    let number: Int
    /// The name given to it, nil for a track that shows as "Track 3".
    var name: String?
    let range: ClosedRange<TimeInterval>
    let parts: [ClosedRange<TimeInterval>]

    var title: String { name ?? "Track \(number)" }
    var joined: Bool { parts.count > 1 }
    var length: TimeInterval { parts.reduce(0) { $0 + $1.upperBound - $1.lowerBound } }
}

/// A saved recording or a draft, for the list on the back of the field.
struct StudioRecording: Identifiable, Equatable, Sendable {
    /// A project's id, or `file:<file name>` for a recording in Muskey/Recordings that has no project (made before
    /// the recording screen existed). Opening one of those makes a project for it.
    let id: String
    var name: String
    var key: String?
    var bpm: Double?
    var duration: TimeInterval
    /// When it was last recorded or saved.
    var date: Date
    /// There are changes since the last Save, or it was never saved.
    var unsaved: Bool
    /// The saved file in Muskey/Recordings, nil for a draft that was never saved.
    var file: URL?
    /// 48 levels from 0 to 1 for the row's small waveform.
    var peaks: [Float]
    /// How many parts the session view shows, 0 when they weren't counted.
    var parts = 0
    var markers = 0
    /// It was never played since it was recorded, so its sleeve on the Recordings box carries a New badge. False for
    /// recordings made before this was kept, which can't tell.
    var isNew = false

    /// The length from which a recording is a session, whose row offers Review.
    static let sessionLength: TimeInterval = 300

    /// A long recording, which the session view splits into parts.
    var isSession: Bool { duration >= Self.sessionLength && parts > 0 }
}

/// A microphone that the recording can use.
struct StudioInput: Identifiable, Equatable, Sendable {
    /// AVAudioSessionPortDescription.uid
    let id: String
    /// As iOS names it: "iPhone Microphone", "AirPods Pro"…
    let name: String
}

/// A held note heard while paused.
struct TunerReading: Equatable, Sendable {
    /// "A", "F♯", "B♭": spelled the ring's way.
    var note: String
    var octave: Int
    /// How far off the note is, −50…50.
    var cents: Double
    var frequency: Double
}

/// Why something on the recording screen didn't work. Shown as a red pill on the control that was pressed.
enum StudioFailure: Equatable, Sendable {
    /// The microphone permission was refused. Recovery: Open Settings.
    case microphoneDenied
    /// The microphone couldn't start. Recovery: Retry.
    case noInput
    /// Save couldn't write the file. Recovery: Retry.
    case saveFailed(String)
}

/// The recording screen's engine. Every property that the screen draws is observable, except the live values
/// marked as read on every frame, which change too often to be observed: the screen reads those in a TimelineView.
@MainActor
protocol RecordingStudio: AnyObject, Observable, SessionAlbumStudio {
    // MARK: The open recording

    /// The id of the open recording (see `StudioRecording.id`), nil before one is opened.
    var recordingID: String? { get }
    /// Its saved name, or the name that Save suggests: the key and tempo heard ("A minor · 92 BPM") or "Recording 4".
    var name: String { get }
    var state: StudioState { get }
    var mode: StudioMode { get set }
    var lanes: [StudioLane] { get }
    /// The lane that Replace records over. The first lane while nothing else was picked.
    var selectedLane: UUID? { get set }
    var takes: [StudioTakes] { get }
    /// A region that playback repeats and that a recording fills with takes, one per pass.
    var loop: ClosedRange<TimeInterval>? { get set }
    /// The length of the recording. It grows while the recording runs, and is read on every frame then.
    var duration: TimeInterval { get }
    /// The key heard so far as a Muskey key name ("F#m", "E"), nil until enough music was heard. Only the parts that
    /// the lanes keep count, as on the Mac.
    var key: String? { get }
    var bpm: Double? { get }
    /// There are changes since the last Save, or the recording was never saved.
    var unsaved: Bool { get }
    /// The recording was saved into Muskey/Recordings before.
    var hasSave: Bool { get }
    var failure: StudioFailure? { get }

    // MARK: Live values, read on every frame

    /// The playhead, in seconds from the start of the recording.
    var position: TimeInterval { get }
    /// The microphone's level from 0 (−60 dBFS) to 1 (0 dBFS), or the output's while playing. In stereo, the louder
    /// channel's.
    var level: Float { get }
    /// The level of each channel, as `level`: left and right while the microphone records in stereo, one otherwise and
    /// while playing.
    var channelLevels: [Float] { get }
    /// The input reached full scale in the last 0.6 seconds.
    var clipping: Bool { get }
    /// 16 bands from 80 Hz to 8 kHz, each 0…1: of the microphone while recording or paused, of the output while playing.
    var bands: [Float] { get }
    /// A steady note, while paused and nothing plays.
    var tuner: TunerReading? { get }
    /// `columns` levels from 0 to 1 over `range`: of one lane, or of the mix when `lane` is nil. A column with no audio
    /// is 0; a column after the end is −1.
    func peaks(lane: UUID?, columns: Int, in range: ClosedRange<TimeInterval>) -> [Float]

    // MARK: What was heard

    /// What a lane sounds like, quarter second by quarter second, in the recording's time, from Apple's sound
    /// classifier as the Mac's microphone recording hears it: the kind of each cell (music, speech, noise, silence),
    /// the cells that the classifier hasn't reached yet (a music score of −1), the edits, and so the parts that the
    /// lane keeps (`regions()`) and the pieces that a tap changes (`pieces()`). Cells where the lane has no audio are
    /// silent. Nil for a lane with no audio yet. While the recording runs it grows, and it is read on every frame then.
    func analysis(of lane: UUID) -> RecordingAnalysis?
    /// The instruments that the stems model heard in windows of a lane's music, in the recording's time, once they were
    /// listened for after Stop (Engine/RecordingInstruments.swift).
    func instrumentWindows(of lane: UUID) -> [InstrumentWindow]
    /// How far listening for the instruments got.
    var instrumentListening: InstrumentListening { get }
    /// Listens for the instruments of the music that wasn't listened to yet, unless a listening runs or a pass records.
    func listenForInstruments()
    /// Listens again after a failure, or once the Instruments model is downloaded.
    func retryInstruments()
    /// The ✕ on the red Instruments button: the failure goes until the next listening.
    func dismissInstruments()
    /// The paired Macs: one that answers separates the windows in place of this device (AppModel sets it).
    var macs: MacService? { get set }
    /// A tap on a lane's waveform: a part that the lane keeps is left out, and a run of one kind that it leaves out is
    /// kept, as `RecordingAnalysis.toggle(at:)` does.
    func togglePart(of lane: UUID, at time: TimeInterval)
    /// A drag of an edge of a part that a lane keeps, as `RecordingAnalysis.moveEdge(of:start:to:)` does.
    func moveEdge(of lane: UUID, part: ClosedRange<TimeInterval>, start: Bool, to time: TimeInterval)
    /// How readily silence, noise and speech are heard, for every lane of the open recording. A change sorts what was
    /// already recorded again at once. A new recording starts with the last one's.
    var sensitivity: RecordingSensitivity { get set }
    /// The kind that the microphone hears now, while recording or paused. Nil while playing, and before the
    /// classifier's first window.
    var hearing: SoundKind? { get }
    /// The recording paused itself after ten minutes of silence (`SilenceStop`), and nothing was recorded since.
    var stoppedBySilence: Bool { get }
    /// Where the sound heard now sits on each of the three sensitivity bars, 0…1, as the Mac's sensitivity row marks
    /// it: a bar filled past its mark takes that sound as its kind. Empty while `hearing` is nil.
    var marks: [SoundKind: Double] { get }
    /// What Save keeps, inside the trim: the time where any lane keeps a part. Empty when no lane keeps a part, and
    /// Save then keeps the whole trim.
    var kept: [ClosedRange<TimeInterval>] { get }

    // MARK: Parts and tracks of a long recording

    /// The kinds kept whole in every lane: music alone at first.
    var keptKinds: Set<SoundKind> { get }
    /// Keeps or leaves out every part of a kind. The taps on its parts are dropped, so the kind decides for each of
    /// them, and a change of sensitivity still moves them.
    func setKept(_ kind: SoundKind, _ kept: Bool)
    /// Keeps or leaves out a part of a lane whole, as `RecordingAnalysis.parts(merging:)` gives the parts.
    func setPart(of lane: UUID, _ range: ClosedRange<TimeInterval>, kept: Bool)
    /// Each kept part as a track, or the kept parts that Join made into one track. Empty while nothing is kept.
    var tracks: [StudioTrack] { get }
    /// Makes the track that holds `time` and the next one a single track, without the parts left out between them.
    func joinTrack(at time: TimeInterval)
    /// Takes the track that holds `time` apart again, into a track for each kept part, when Join made it.
    func splitTrack(at time: TimeInterval)
    /// Cuts the part that holds `time` in two there, in every lane, so that each half is enabled, disabled and named
    /// alone. An enabled part becomes two tracks.
    func splitPart(at time: TimeInterval)
    /// Takes away the cut that Split part made at `time`, so the two parts are one again.
    func joinPart(at time: TimeInterval)
    /// Where Split part cut parts, sorted.
    var partCuts: [TimeInterval] { get }
    /// Names the track or the part that holds `time`. An empty name takes the name away.
    func setName(_ name: String, at time: TimeInterval, track: Bool)
    /// The name given to the part over `range`, nil when it has none.
    func partName(_ range: ClosedRange<TimeInterval>) -> String?
    /// Plays only `ranges` (sorted) one after the other, without the time between them, and stops at the end of the
    /// last one: from `time` when it is inside one of them or before one, from the start of the first one otherwise.
    func play(only ranges: [ClosedRange<TimeInterval>], from time: TimeInterval?)
    /// Plays the kept parts as `play(only:from:)` does, and with a loop only the kept time inside it, over and over (the
    /// whole loop when none of it is kept). What plays changes with the edits and the loop while it plays: a playhead
    /// in time that is no longer kept moves on to the next kept part.
    func playKept(from time: TimeInterval?)

    // MARK: Transport

    /// Opens a new, empty recording. It records nothing until `record()`.
    func newRecording()
    /// Opens a saved recording or a draft. The one that was open stays as a draft when it has unsaved changes.
    func open(_ id: String) async throws
    /// Opens a saved recording for Save changes under its album, without the audio engine, so the microphone stays off
    /// and the player isn't stopped. Playing or recording starts the engine, as after `close()`.
    func load(_ id: String) async throws
    /// Records from the playhead: at the end of the recording it continues the selected lane; inside earlier audio it
    /// records as `mode` says, after the pre-roll; with a loop, it records takes over the loop until `pause()`.
    func record()
    /// Stops recording or playing. The playhead stays where it was.
    func pause()
    /// Plays the mix from the playhead (from the start when the playhead is at the end).
    func play()
    func seek(to time: TimeInterval)
    func chooseTake(_ takes: UUID, _ index: Int)
    func setVolume(_ volume: Float, of lane: UUID)
    /// Removes a lane. `undoDeleteLane()` brings back the last one removed until another change is made.
    func deleteLane(_ lane: UUID)
    func undoDeleteLane()
    /// Clears `failure`.
    func dismissFailure()

    // MARK: Markers

    /// The open recording's markers, sorted by time. Marker 1 is the first one.
    var markers: [StudioMarker] { get }
    /// Drops a marker at `time`, saved at once, so that it survives a crash as the clips do. It is a change to the
    /// recording, which Discard takes back. Returns nil without a recording, outside it, or within a quarter of a second
    /// of another marker.
    @discardableResult
    func addMarker(at time: TimeInterval) -> StudioMarker?
    func removeMarker(_ id: UUID)
    /// Names a marker. An empty name takes the name away.
    func nameMarker(_ id: UUID, _ name: String)

    // MARK: Saving

    /// The part that Save keeps, nil for all of it.
    var trim: ClosedRange<TimeInterval>? { get set }
    /// The part from just before the first sound to just after the last one.
    func autoTrim() -> ClosedRange<TimeInterval>?
    /// Mixes the lanes, as set, into an Apple Lossless file in Muskey/Recordings named `name` (replacing the earlier
    /// save of this recording), drops the takes that weren't chosen, and stores the key and tempo for the library.
    /// Only `kept` is saved, its parts joined with 15 ms fades, as the Mac's Save Song does with a recording; inside
    /// it, the parts that a lane leaves out are muted with 15 ms fades. With nothing kept, the whole trim is saved.
    func save(name: String) async throws -> URL
    /// Drops the changes since the last Save. A recording that was never saved is deleted.
    func discard()
    /// Stops the microphone and playback when the screen closes. A recording with unsaved changes stays as a draft.
    func close()
    /// The microphone and the output run. Off while the screen is closed, and while the app is in the background with
    /// nothing recording or playing.
    var engineRunning: Bool { get }

    // MARK: The list

    /// Saved recordings and drafts, newest first.
    var recordings: [StudioRecording] { get }
    /// Deletes a recording: its file and its project. `undoDelete()` brings back the last one until another delete.
    func delete(_ id: String)
    func undoDelete()

    // MARK: Input

    var inputs: [StudioInput] { get }
    /// The id of the microphone in use, nil for iOS's choice.
    var input: String? { get set }
    /// Input gain in decibels, −12…+12, 0 by default.
    var gain: Float { get set }
    /// The microphone plays in the headphones while recording.
    var monitor: Bool { get set }
    /// Headphones are connected, so Monitor can play without feedback.
    var canMonitor: Bool { get }
    /// iOS's voice processing on the microphone: noise suppression and echo cancellation.
    var voiceIsolation: Bool { get set }
    /// The microphone in use can record two channels: the built-in microphones of iPhones that support stereo, or an
    /// audio interface with two inputs or more. False for Bluetooth microphones such as AirPods, and while Voice
    /// isolation is on, which records one channel.
    var canRecordStereo: Bool { get }
    /// Records left and right while `canRecordStereo` is true, one channel otherwise. Kept for the next recordings, true
    /// by default. Each clip keeps the channels that it was recorded in, and Save writes a stereo file when a lane that
    /// is heard has a stereo part, with the mono parts in the middle.
    var stereo: Bool { get set }
    /// Seconds played before a recording that starts inside earlier audio: 0, 1, 2 or 4. 2 by default.
    var preRoll: TimeInterval { get set }
}
