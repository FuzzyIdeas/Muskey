@testable import Muskey
import SwiftUI
import XCTest

@MainActor
final class RecordingActivityTests: XCTestCase {
    typealias State = RecordingActivityAttributes.ContentState

    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let silent = [Double](repeating: 0, count: 6)

    private func state(_ studio: StudioState, at position: TimeInterval, name: String = "Recording 5", key: String? = nil,
                       bpm: Double? = nil, levels: [Double] = [], after seconds: TimeInterval = 0, last: State? = nil) -> State {
        RecordingActivity.state(studio: studio, position: position, name: name, key: key, bpm: bpm, levels: levels,
                                now: now.addingTimeInterval(seconds), last: last)
    }

    // MARK: Content

    func testDetails() {
        XCTAssertEqual(RecordingActivity.details(key: "Am", bpm: 92, name: "Recording 4"), "A minor · 92 BPM")
        XCTAssertEqual(RecordingActivity.details(key: "F#m", bpm: 76.4, name: "Bridge idea"), "F♯ minor · 76 BPM")
        XCTAssertEqual(RecordingActivity.details(key: "Bb", bpm: nil, name: "Bridge idea"), "B♭ major")
        XCTAssertEqual(RecordingActivity.details(key: nil, bpm: 104.6, name: "Bridge idea"), "105 BPM")
        XCTAssertEqual(RecordingActivity.details(key: nil, bpm: 0, name: "Recording 5"), "")
        XCTAssertEqual(RecordingActivity.details(key: nil, bpm: nil, name: "Recording 5"), "")
        // The name that Save suggests says the same, so the line under it stays empty.
        XCTAssertEqual(RecordingActivity.details(key: "Am", bpm: 92, name: "A minor · 92 BPM"), "")
    }

    func testBars() {
        XCTAssertEqual(RecordingActivity.bars([0.2, 0.5], running: true), [0, 0, 0, 0, 0.2, 0.5])
        XCTAssertEqual(RecordingActivity.bars([0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 1.4, -1], running: true), [0.3, 0.4, 0.5, 0.6, 1, 0])
        XCTAssertEqual(RecordingActivity.bars([0.123_456], running: true).last, 0.12)
        XCTAssertEqual(RecordingActivity.bars([.nan, .infinity], running: true), silent)
        XCTAssertEqual(RecordingActivity.bars([0.5, 0.7], running: false), silent)
        XCTAssertEqual(RecordingActivity.bars([], running: true), silent)
    }

    func testTimerWhileRecording() {
        let first = state(.recording, at: 42, levels: [0.4, 0.6])
        XCTAssertTrue(first.recording)
        XCTAssertFalse(first.playing)
        XCTAssertTrue(first.running)
        XCTAssertEqual(first.since, now)
        XCTAssertEqual(first.elapsed, 42)
        XCTAssertNil(first.pauseTime)
        XCTAssertEqual(first.timerRange.lowerBound, now.addingTimeInterval(-42))
        XCTAssertEqual(first.time(at: now.addingTimeInterval(5)), 47, accuracy: 0.001)
        XCTAssertEqual(first.levels, [0, 0, 0, 0, 0.4, 0.6])

        // A refresh of the bars that finds the playhead where the timer is keeps the timer, so it doesn't jump.
        let refreshed = state(.recording, at: 45.3, levels: [0.5, 0.5, 0.5, 0.5, 0.5, 0.5], after: 3, last: first)
        XCTAssertEqual(refreshed.since, now)
        XCTAssertEqual(refreshed.elapsed, 42)
        XCTAssertEqual(refreshed.levels, [0.5, 0.5, 0.5, 0.5, 0.5, 0.5])

        // A loop that went back to its start moves it.
        let looped = state(.recording, at: 22, after: 4, last: refreshed)
        XCTAssertEqual(looped.since, now.addingTimeInterval(4))
        XCTAssertEqual(looped.elapsed, 22)
    }

    func testTimerWhilePaused() {
        let recording = state(.recording, at: 40, levels: [0.8])
        let paused = state(.paused, at: 47.5, levels: [0.8], after: 7.5, last: recording)
        XCTAssertFalse(paused.recording)
        XCTAssertFalse(paused.running)
        XCTAssertEqual(paused.elapsed, 47.5)
        XCTAssertEqual(paused.since, now.addingTimeInterval(7.5))
        XCTAssertEqual(paused.time(at: now.addingTimeInterval(100)), 47.5)
        XCTAssertEqual(paused.levels, silent)
        // The timer text stands at the pause time, 47.5 seconds after its start: 0:47.
        XCTAssertEqual(paused.pauseTime.map { $0.timeIntervalSince(paused.timerRange.lowerBound) } ?? -1, 47.5, accuracy: 0.001)

        // A name heard while paused keeps the timer as it was.
        let named = state(.paused, at: 47.5, name: "A minor · 92 BPM", key: "Am", bpm: 92, after: 20, last: paused)
        XCTAssertEqual(named.since, paused.since)
        XCTAssertEqual(named.elapsed, 47.5)
        XCTAssertEqual(named.details, "")
        // A seek while paused moves it.
        let moved = state(.paused, at: 10, after: 30, last: named)
        XCTAssertEqual(moved.elapsed, 10)
        XCTAssertEqual(moved.time(at: now.addingTimeInterval(60)), 10)

        // Recording again starts a new run from the playhead.
        let again = state(.recording, at: 10, after: 31, last: moved)
        XCTAssertTrue(again.running)
        XCTAssertEqual(again.since, now.addingTimeInterval(31))
        XCTAssertEqual(again.time(at: now.addingTimeInterval(33)), 12, accuracy: 0.001)
    }

    func testPreRollAndPlayback() {
        let preRoll = state(.preRoll, at: 18)
        XCTAssertTrue(preRoll.recording)
        XCTAssertTrue(preRoll.running)
        let playing = state(.playing, at: 30, levels: [0.3])
        XCTAssertFalse(playing.recording)
        XCTAssertTrue(playing.playing)
        XCTAssertTrue(playing.running)
        XCTAssertEqual(playing.levels.last, 0.3)
    }

    func testStateFromTheMockStudio() {
        let studio = MockRecordingStudio(scenario: "paused")
        let state = RecordingActivity.state(studio: studio.state, position: studio.position, name: studio.name, key: studio.key,
                                            bpm: studio.bpm, levels: [Double(studio.level)], now: now, last: nil)
        XCTAssertEqual(state.name, "Recording 4")
        XCTAssertEqual(state.details, "A minor · 92 BPM")
        XCTAssertFalse(state.running)
        XCTAssertEqual(state.elapsed, 52)
        XCTAssertEqual(state.levels, silent)
    }

    func testContentStateRoundTrip() throws {
        let state = state(.recording, at: 61.4, name: "Hallway chords", key: "D", bpm: 104, levels: [0.1, 0.9])
        let data = try JSONEncoder().encode(state)
        XCTAssertEqual(try JSONDecoder().decode(State.self, from: data), state)
    }

    // MARK: Kinds and the last five minutes

    /// A made-up analysis: `runs` of a kind, each `(kind, seconds)`, scored as the classifier scores them.
    private func analysis(_ runs: [(SoundKind, Double)], unscoredTail: Double = 0) -> RecordingAnalysis {
        var analysis = RecordingAnalysis(rate: 48000)
        for (kind, seconds) in runs {
            for _ in 0 ..< Int(seconds / RecordingAnalysis.cell) {
                analysis.addCell(level: kind == .silence ? -80 : -12)
                let i = analysis.levels.count - 1
                let scores: (Float, Float, Float) = switch kind {
                case .music: (0.95, 0.05, 0)
                case .speech: (0.1, 0.9, 0)
                case .noise: (0.1, 0.1, 0)
                case .silence: (0, 0, 0.9)
                }
                analysis.music[i] = scores.0
                analysis.speech[i] = scores.1
                analysis.silence[i] = scores.2
            }
        }
        // Cells that the classifier hasn't reached: a music score of −1.
        for _ in 0 ..< Int(unscoredTail / RecordingAnalysis.cell) { analysis.addCell(level: -12) }
        return analysis
    }

    func testHistoryOfALongRecording() {
        // 20 minutes of music, then 2 minutes of talk and 3 of silence: the last five minutes are 40% talk.
        let long = analysis([(.music, 1200), (.speech, 120), (.silence, 180)])
        let history = RecordingActivity.history([long], position: 1500)
        XCTAssertEqual(history.count, RecordingActivity.historyCells)
        XCTAssertEqual(history, String(repeating: "s", count: 24) + String(repeating: "q", count: 36))
        // A minute back, the music shows at the start.
        XCTAssertEqual(String(RecordingActivity.history([long], position: 1440).prefix(12)), String(repeating: "m", count: 12))
    }

    func testHistoryOfAShortRecording() {
        // 30 seconds in: the first 54 bars are before the recording.
        let short = analysis([(.speech, 10), (.music, 20)])
        let history = RecordingActivity.history([short], position: 30)
        XCTAssertEqual(history, String(repeating: " ", count: 54) + "ss" + String(repeating: "m", count: 4))
        // Nothing recorded yet: an empty strip.
        XCTAssertEqual(RecordingActivity.history([], position: 0), String(repeating: " ", count: 60))
    }

    func testHistoryLeavesTimeNotSortedYetEmpty() {
        let waiting = analysis([(.music, 290)], unscoredTail: 10)
        let history = RecordingActivity.history([waiting], position: 300)
        XCTAssertEqual(history, String(repeating: "m", count: 58) + "  ")
    }

    func testHistoryTakesTheLoudestLane() {
        // A silent lane under a lane of music: the bars show the music.
        let quiet = analysis([(.silence, 300)])
        let loud = analysis([(.silence, 150), (.music, 150)])
        XCTAssertEqual(RecordingActivity.history([quiet, loud], position: 300),
                       String(repeating: "q", count: 30) + String(repeating: "m", count: 30))
    }

    func testHistoryLetters() {
        for kind in RecordingHeard.allCases {
            XCTAssertEqual(RecordingHeard(letter: kind.letter), kind)
        }
        XCTAssertNil(RecordingHeard(letter: " "))
        XCTAssertEqual(SoundKind.allCases.map { RecordingHeard($0).title }, SoundKind.allCases.map(\.title))
    }

    func testStateWithKindsRoundTripsSmall() throws {
        var state = state(.recording, at: 1500, name: "Monday session", key: "Am", bpm: 92, levels: [0.4, 0.5, 0.6, 0.7, 0.8, 0.9])
        state.heard = .speech
        state.history = RecordingActivity.history([analysis([(.music, 1200), (.speech, 300)])], position: 1500)
        state.marks = 12
        let data = try JSONEncoder().encode(state)
        XCTAssertEqual(try JSONDecoder().decode(State.self, from: data), state)
        // Far inside the 4 KB that an update may carry.
        XCTAssertLessThan(data.count, 1024)
    }

    // MARK: Silence

    func testSilenceStopsAfterTheLimit() {
        var stop = SilenceStop(limit: 600)
        XCTAssertFalse(stop.heard(.music, at: 0))
        XCTAssertFalse(stop.heard(.silence, at: 10))
        XCTAssertFalse(stop.heard(.silence, at: 609))
        XCTAssertTrue(stop.heard(.silence, at: 610))
    }

    func testSoundStartsTheSilenceOver() {
        var stop = SilenceStop(limit: 600)
        XCTAssertFalse(stop.heard(.silence, at: 0))
        XCTAssertFalse(stop.heard(.silence, at: 500))
        // A cough at 500 s: the ten minutes count from the next silence.
        XCTAssertFalse(stop.heard(.noise, at: 500.25))
        XCTAssertFalse(stop.heard(.silence, at: 500.5))
        XCTAssertFalse(stop.heard(.silence, at: 1000))
        XCTAssertTrue(stop.heard(.silence, at: 1100.5))
        // Nothing sorted yet counts as sound.
        stop.reset()
        XCTAssertFalse(stop.heard(.silence, at: 2000))
        XCTAssertFalse(stop.heard(nil, at: 2400))
        XCTAssertFalse(stop.heard(.silence, at: 2700))
        XCTAssertNil(SilenceStop(limit: 600).since)
    }

    func testSilenceLimitIsTenMinutes() {
        XCTAssertEqual(SilenceStop.standard, 600)
    }

    func testMockStopsAfterSilence() async throws {
        let studio = MockRecordingStudio(scenario: "recording")
        XCTAssertFalse(studio.stoppedBySilence)
        // The mock hears speech, music and silence in turn; with a limit this short, the first silence stops it.
        studio.silenceLimit = 0.5
        let deadline = Date().addingTimeInterval(30)
        while studio.state == .recording, Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(studio.state, .paused)
        XCTAssertTrue(studio.stoppedBySilence)
        let paused = RecordingActivity.state(studio: studio.state, position: studio.position, name: studio.name, key: nil, bpm: nil,
                                             levels: [], now: now, last: nil)
        XCTAssertFalse(paused.running)
        // Recording again clears it.
        studio.record()
        XCTAssertFalse(studio.stoppedBySilence)
        studio.pause()
    }

    // MARK: The list

    func testRowOfASession() {
        var row = StudioRecording(id: "a", name: "Monday session", duration: 3120, date: now, unsaved: true, file: nil, peaks: [],
                                  parts: 9, markers: 3)
        XCTAssertTrue(row.isSession)
        XCTAssertEqual(RecordingText.parts(row), "9 parts · 3 markers")
        row.parts = 1
        row.markers = 1
        XCTAssertEqual(RecordingText.parts(row), "1 part · 1 marker")
        row.markers = 0
        XCTAssertEqual(RecordingText.parts(row), "1 part")
        // A short take, or one whose parts weren't counted, has no Review.
        row.duration = 102
        XCTAssertFalse(row.isSession)
        row.duration = 3120
        row.parts = 0
        XCTAssertFalse(row.isSession)
    }

    func testMockSessionWaitsAtTheTop() {
        let studio = MockRecordingStudio(scenario: "session")
        let first = studio.recordings.first
        XCTAssertEqual(first?.name, "Monday session")
        XCTAssertEqual(first?.isSession, true)
        XCTAssertEqual(first?.markers, 3)
        XCTAssertEqual(studio.recordingID, first?.id)
        XCTAssertEqual(studio.markers.count, 3)
    }

    // MARK: The button

    func testButtonPausesAndRecords() {
        let studio = MockRecordingStudio(scenario: "recording")
        XCTAssertEqual(studio.state, .recording)
        // A Record button drawn before the latest update does nothing while recording.
        RecordingToggleIntent.apply(pause: false, to: studio)
        XCTAssertEqual(studio.state, .recording)
        RecordingToggleIntent.apply(pause: true, to: studio)
        XCTAssertEqual(studio.state, .paused)
        RecordingToggleIntent.apply(pause: true, to: studio)
        XCTAssertEqual(studio.state, .paused)
        RecordingToggleIntent.apply(pause: false, to: studio)
        XCTAssertEqual(studio.state, .recording)
        studio.pause()

        let playing = MockRecordingStudio(scenario: "paused")
        playing.play()
        RecordingToggleIntent.apply(pause: true, to: playing)
        XCTAssertEqual(playing.state, .paused)
    }

    /// The activity stays only while something records, while a start from a control waits for the studio, and after a
    /// pause made with its own button or by ten minutes of silence.
    func testActivityStaysOnlyWhileSomethingRecords() {
        let keeps = RecordingActivity.keeps
        XCTAssertTrue(keeps(.recording, false, false, false))
        XCTAssertTrue(keeps(.preRoll, false, false, false))
        // A pause on the screen, or a recording that never started, leaves nothing live.
        XCTAssertFalse(keeps(.paused, false, false, false))
        XCTAssertFalse(keeps(.playing, false, false, false))
        XCTAssertTrue(keeps(.paused, false, true, false))
        XCTAssertTrue(keeps(.paused, false, false, true))
        // Playback after a pause from the activity ends it.
        XCTAssertFalse(keeps(.playing, false, true, false))
        // A start from the Lock Screen control waits for the studio to record.
        XCTAssertTrue(keeps(.paused, true, false, false))
    }

    func testTimeSampleGrowsAheadOfTheTime() {
        XCTAssertEqual(RecordingTime.sample(time: 52), "0:00")
        XCTAssertEqual(RecordingTime.sample(time: 754), "00:00")
        XCTAssertEqual(RecordingTime.sample(time: 3700), "0:00:00")
        // Ahead of an update that iOS holds back: 9:35 already gets the width of 10:00.
        XCTAssertEqual(RecordingTime.sample(time: 575), "00:00")
        XCTAssertEqual(RecordingTime.text(52), "0:52")
        XCTAssertEqual(RecordingTime.text(3725), "1:02:05")
    }

    // MARK: Renders

    /// Draws the Lock Screen card and the Dynamic Island's layouts to PNG files, in light and dark mode. The island is
    /// drawn as a black shape around the views that the activity gives it, the way iOS places them.
    func testRenderRecordingActivity() throws {
        let folder = ProcessInfo.processInfo.environment["MUSKEY_RENDER_DIR"].map(URL.init(fileURLWithPath:))
            ?? FileManager.default.temporaryDirectory
        let start = Date()
        let states: [(String, State)] = [
            ("recording", State(recording: true, since: start, elapsed: 102, name: "Recording 4", details: "A minor · 92 BPM",
                                levels: [0.35, 0.62, 0.9, 0.5, 0.74, 0.4])),
            ("paused", State(recording: false, since: start, elapsed: 102, name: "Recording 4", details: "A minor · 92 BPM", levels: silent)),
            ("playing", State(recording: false, playing: true, since: start, elapsed: 52, name: "Hallway chords", details: "D major · 104 BPM",
                              levels: [0.5, 0.42, 0.66, 0.8, 0.55, 0.3])),
            ("suggested", State(recording: true, since: start, elapsed: 47, name: "A minor · 92 BPM", details: "",
                                levels: [0.2, 0.3, 0.55, 0.7, 0.45, 0.6])),
            ("starting", State(recording: true, since: start, elapsed: 0, name: "Recording 5", details: "", levels: silent)),
            ("long", State(recording: true, since: start, elapsed: 754, name: "Hallway chords for the second verse, slower this time",
                           details: "F♯ minor · 104 BPM", levels: [0.8, 0.95, 0.7, 1, 0.85, 0.9])),
            ("hour", State(recording: false, since: start, elapsed: 3725, name: "Rehearsal", details: "E♭ major · 120 BPM", levels: silent)),
            ("kinds", State(recording: true, since: start, elapsed: 1514, name: "Monday session", details: "A minor · 92 BPM",
                            levels: [0.3, 0.5, 0.42, 0.6, 0.38, 0.45], marks: 3, heard: .speech,
                            history: String(repeating: "m", count: 22) + "nnqqq" + String(repeating: "s", count: 9) + String(repeating: "m", count: 18) + "ssssss")),
            ("kinds-start", State(recording: true, since: start, elapsed: 42, name: "Recording 6", details: "", levels: [0.6, 0.7, 0.5, 0.8, 0.6, 0.7],
                                  heard: .music, history: String(repeating: " ", count: 52) + "qsmmmmmm")),
            ("silence-stop", State(recording: false, since: start, elapsed: 2730, name: "Monday session", details: "A minor · 92 BPM",
                                   levels: silent, marks: 3, history: "mmmmmm" + String(repeating: "q", count: 54), stoppedBySilence: true)),
            ("kinds-paused", State(recording: false, since: start, elapsed: 1514, name: "Monday session", details: "A minor · 92 BPM",
                                   levels: silent, marks: 3, history: String(repeating: "m", count: 40) + String(repeating: "s", count: 20))),
        ]
        for (name, state) in states {
            for scheme in [ColorScheme.dark, .light] {
                let card = RecordingLockScreenView(state: state)
                    .frame(width: 370)
                    .background(RecordingPalette.card.background, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .padding(14)
                    .background(scheme == .dark ? Color(white: 0.12) : Color(white: 0.82))
                try render(card, scheme: scheme, to: folder.appendingPathComponent("recording-live-\(name)-lock-\(scheme == .dark ? "dark" : "light").png"))
            }
            try render(island(state), scheme: .dark, to: folder.appendingPathComponent("recording-live-\(name)-island.png"))
        }
    }

    /// The compact, minimal and expanded island, one under the other, over a grey wallpaper.
    private func island(_ state: State) -> some View {
        VStack(spacing: 16) {
            HStack(spacing: 0) {
                RecordingIslandClock(state: state)
                    .padding(.leading, 14)
                Spacer(minLength: 96)
                RecordingIslandLevel(state: state)
                    .padding(.trailing, 14)
            }
            .frame(width: 250, height: 37)
            .background(.black, in: Capsule())
            HStack(spacing: 8) {
                Capsule().fill(.black).frame(width: 126, height: 37)
                RecordingDot(state: state, surface: .island, size: 10)
                    .frame(width: 37, height: 37)
                    .background(.black, in: Circle())
            }
            VStack(spacing: 10) {
                HStack(alignment: .center) {
                    RecordingIslandExpandedClock(state: state)
                    Spacer(minLength: 0)
                    RecordingButton(state: state, surface: .island, size: 44)
                        .padding(.trailing, 4)
                }
                .frame(height: 52)
                RecordingIslandExpandedDetails(state: state)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 16)
            .frame(width: 370)
            .background(.black, in: RoundedRectangle(cornerRadius: 44, style: .continuous))
        }
        .padding(16)
        .background(Color(white: 0.45))
    }

    /// Draws with the colour scheme alone and leaves the trait collection as it is, so a dynamic UIColor, which the
    /// Live Activity's renderer resolves in the extension's appearance, shows up wrong here too.
    private func render(_ view: some View, scheme: ColorScheme, to url: URL) throws {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, scheme))
        renderer.scale = 3
        let data = renderer.uiImage?.pngData()
        try XCTUnwrap(data).write(to: url)
        print("rendered \(url.path)")
    }
}
