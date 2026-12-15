import ActivityKit
import Foundation
import os
import UIKit

/// Starts, updates and ends the Live Activity of a recording. It starts when a recording starts on the recording
/// screen, which is in front then, or right before a recording that the Record control, a quick action or a shortcut
/// starts (`begin`). It changes with the studio's state, name, key, tempo and markers. It ends as soon as nothing
/// records: at a pause on the screen, at playback, and when the screen closes. Only a pause made with the activity's
/// own button, and a pause after ten minutes of silence, keep it, with Record on it. The level bars, the kind of sound heard now and the strip of the last five minutes are refreshed about once
/// a second, in the same update, and only while the app is in the background, where the Lock Screen and the Dynamic
/// Island show them. Updates are local, with no pushes: the app runs in the background while it records.
///
/// iOS ends a Live Activity after eight hours, and a person can remove it from the Lock Screen. A recording that iOS
/// ended the activity of gets a new one (which iOS may refuse while the app is in the background, and which is asked
/// for again when the app becomes active), and one that has run for six hours is replaced whenever the app becomes
/// active. An activity that the person removed stays away until the next recording.
@MainActor
final class RecordingActivity {
    typealias State = RecordingActivityAttributes.ContentState

    static let shared = RecordingActivity()

    /// Seconds between refreshes of the level bars while the app is in the background.
    nonisolated static let levelInterval: TimeInterval = 1
    /// Level samples per refresh, one per bar.
    nonisolated static let barCount = 6
    /// How far the timer may drift from the playhead before an update moves it. Smaller drifts are left alone, so
    /// the timer doesn't jump on every refresh of the bars.
    nonisolated static let timerSlack: TimeInterval = 0.5
    /// The age at which an activity is replaced while the app is in front, well before iOS ends it at eight hours.
    nonisolated static let renewAge: TimeInterval = 6 * 3600
    /// The strip of kinds: the last five minutes in 60 bars of five seconds, 60 letters in each update, well inside
    /// the 4 KB that ActivityKit allows.
    nonisolated static let historySpan: TimeInterval = 300
    nonisolated static let historyCells = 60

    private weak var model: AppModel?
    private(set) var activity: Activity<RecordingActivityAttributes>?
    private(set) var lastSent: State?
    /// Every update sent, for the log.
    private(set) var sentCount = 0
    private var watcher: ChangeWatcher?
    private var observers: [NSObjectProtocol] = []
    private var meter: Task<Void, Never>?
    private var levels: [Double] = []
    private var inBackground = false
    /// With `--recording-activity`, the activity runs from the studio without the recording screen, and the app asks
    /// for background time, so the Dynamic Island and the Lock Screen can be checked in the iOS Simulator with the
    /// mock studio, which records nothing and so doesn't keep the app running.
    private var forced = false
    private var keepAlive: UIBackgroundTaskIdentifier = .invalid
    private var startedAt: Date?
    /// Follows the activity's state, for the end that iOS or the person brings.
    private var watching: Task<Void, Never>?
    /// The recording whose activity the person removed from the Lock Screen, which doesn't get another one.
    private var removedFor: String?
    /// A start from a control (`begin`) waits for the studio to record, which ends with `began()`.
    private var starting = false
    /// The studio was paused with the activity's button, which keeps the activity until it records again.
    private var pausedByButton = false
    /// Stop on the recording screen ended the take, so a pause after ten minutes of silence no longer keeps the
    /// activity, until the studio records again.
    private var finishedTake = false
    let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "RecordingActivity")

    func attach(_ model: AppModel) {
        guard self.model == nil else { return }
        endAll()
        guard let studio = model.studio else { return }
        self.model = model
        forced = ProcessInfo.processInfo.arguments.contains("--recording-activity")
        inBackground = UIApplication.shared.applicationState == .background
        watcher = ChangeWatcher({
            _ = model.recordingScreen
            _ = studio.recordingID
            _ = studio.state
            _ = studio.name
            _ = studio.key
            _ = studio.bpm
            _ = studio.markers.count
            _ = studio.stoppedBySilence
        }) { [weak self] in self?.reconcile() }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.movedToBackground(true) }
            },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.movedToBackground(false) }
            },
            // A request made before the app was in front failed; it's made again once it is.
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.renewIfOld()
                    self?.reconcile()
                }
            },
        ]
        reconcile()
    }

    /// Starts, updates or ends the activity to match the screen and the studio.
    func reconcile() {
        guard let model, let studio = model.studio else { return }
        guard model.recordingScreen || forced else {
            end()
            return
        }
        if Self.recording(studio.state) {
            pausedByButton = false
            finishedTake = false
        }
        if activity == nil {
            // Opening the screen without recording, on the recordings, doesn't start it.
            guard Self.recording(studio.state) else { return }
            if let removedFor, removedFor == studio.recordingID { return }
            start(studio)
        } else if Self.keeps(studio.state, starting: starting, pausedByButton: pausedByButton,
                             stoppedBySilence: studio.stoppedBySilence && !finishedTake) {
            send(state(of: studio))
        } else {
            // Nothing records, so nothing on the Lock Screen is live. The next recording starts a new one.
            end(keepingRemoval: true)
            return
        }
        updateMeter()
    }

    /// Whether a running activity stays: while the studio records or counts in, while a start from a control waits
    /// for the studio to record, and while a pause made with the activity's button or a pause after ten minutes of
    /// silence holds.
    nonisolated static func keeps(_ state: StudioState, starting: Bool, pausedByButton: Bool, stoppedBySilence: Bool) -> Bool {
        if recording(state) || starting { return true }
        return state == .paused && (pausedByButton || stoppedBySilence)
    }

    /// The activity's button pauses the studio: the activity stays, with Record on it.
    func pausedFromButton() {
        pausedByButton = true
    }

    /// Stop on the recording screen: the take is over and the Session screen opens, so the activity ends even after a
    /// pause from its own button or a silence stop.
    func finishedFromScreen() {
        pausedByButton = false
        finishedTake = true
        reconcile()
    }

    /// A start from a control has recorded, or failed to: the activity stays only if the studio records.
    func began() {
        starting = false
        reconcile()
    }

    /// Starts the activity right before a recording that the Record control, a quick action or a shortcut starts, while
    /// the studio is still paused, since iOS stops a recording that an `AudioRecordingIntent` started without a Live
    /// Activity. `reconcile()` fills in the recording's name once it records.
    func begin(_ studio: RecordingStudio) {
        guard let model, model.recordingScreen || forced else { return }
        removedFor = nil
        guard activity == nil else { return }
        starting = start(studio, recording: true)
    }

    /// Sends the studio's state at once and waits until the activity shows it. Called by the activity's buttons.
    func refresh() async {
        guard let activity, let studio = model?.studio else { return }
        let state = state(of: studio)
        guard state != lastSent else { return }
        lastSent = state
        sentCount += 1
        log.info("Recording Live Activity button: \(state.running ? "running" : "paused", privacy: .public) at \(String(format: "%.1f", state.elapsed), privacy: .public) s")
        updateMeter()
        await activity.update(Self.content(state))
    }

    // MARK: Content

    /// Recording, or in the pre-roll that leads into it.
    nonisolated static func recording(_ state: StudioState) -> Bool { state == .recording || state == .preRoll }

    private func state(of studio: RecordingStudio) -> State {
        let position = studio.position
        var state = Self.state(studio: studio.state, position: position, name: studio.name, key: studio.key, bpm: studio.bpm,
                               levels: levels, now: Date(), last: lastSent, marks: studio.markers.count)
        state.heard = studio.state == .recording ? studio.hearing.map(RecordingHeard.init) : nil
        state.history = studio.state == .playing ? "" : Self.history(studio.lanes.compactMap { studio.analysis(of: $0.id) }, position: position)
        state.stoppedBySilence = studio.stoppedBySilence && studio.state == .paused
        return state
    }

    /// The kinds of the `historySpan` seconds up to `position`, the oldest first, as `RecordingHeard` letters: for each
    /// bar, the kind of the loudest quarter second of the loudest lane, as the waveform's strip picks it (`KindRow`).
    /// A space for time before the recording and for time that the classifier hasn't reached yet.
    static func history(_ analyses: [RecordingAnalysis], position: TimeInterval) -> String {
        let step = historySpan / Double(historyCells)
        let start = position - historySpan
        // Only the cells inside the window are sorted, so a long recording costs no more than a short one.
        let first = max(0, Int((start / RecordingAnalysis.cell).rounded(.down)))
        let last = max(first, Int((position / RecordingAnalysis.cell).rounded(.up)))
        let row = KindRow(analyses.map { $0.cells(first ..< last) }, regions: [])
        let offset = Double(first) * RecordingAnalysis.cell
        return String((0 ..< historyCells).map { i -> Character in
            let from = start + Double(i) * step, to = min(position, from + step)
            guard to > 0, to > from else { return " " }
            return row.kind(from: max(0, from) - offset, to: to - offset).map { RecordingHeard($0).letter } ?? " "
        })
    }

    /// The content state for the studio's values. `last` is the state sent before, whose timer stays when it still
    /// shows the playhead within `timerSlack`.
    static func state(studio: StudioState, position: TimeInterval, name: String, key: String?, bpm: Double?,
                      levels: [Double], now: Date, last: State?, marks: Int = 0) -> State {
        let recording = recording(studio), playing = studio == .playing
        var state = State(recording: recording, playing: playing, since: now, elapsed: max(0, position), name: name,
                          details: details(key: key, bpm: bpm, name: name), levels: bars(levels, running: recording || playing),
                          marks: marks)
        if let last, last.running == state.running, abs(last.time(at: now) - state.elapsed) < (state.running ? timerSlack : 0.05) {
            state.since = last.since
            state.elapsed = last.elapsed
        }
        return state
    }

    /// "A minor · 92 BPM", "92 BPM", or nothing before a key or a tempo is heard. Nothing when the name already says
    /// the same, as the name that Save suggests does.
    static func details(key: String?, bpm: Double?, name: String) -> String {
        var parts: [String] = []
        if let key, let musicKey = MusicKey(key) { parts.append(musicKey.longName) }
        if let bpm, bpm > 0 { parts.append("\(Int(bpm.rounded())) BPM") }
        let text = parts.joined(separator: " · ")
        return text == name ? "" : text
    }

    /// The last `barCount` levels, oldest first, from 0 to 1 in steps of 0.01, padded with 0 at the start. All 0
    /// while the time stands still.
    static func bars(_ levels: [Double], running: Bool) -> [Double] {
        guard running else { return Array(repeating: 0, count: barCount) }
        let last = levels.suffix(barCount).map { ($0.isFinite ? min(1, max(0, $0)) : 0) }
        return (Array(repeating: 0, count: barCount - last.count) + last).map { ($0 * 100).rounded() / 100 }
    }

    static func content(_ state: State) -> ActivityContent<State> {
        // Above the lyrics activity, in the rare case that both run.
        ActivityContent(state: state, staleDate: nil, relevanceScore: 100)
    }

    // MARK: Lifecycle

    /// Asks iOS for the activity. `recording` shows the time running from 0:00 before the studio records. Returns
    /// whether it started.
    @discardableResult
    private func start(_ studio: RecordingStudio, recording: Bool = false) -> Bool {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            log.info("Live Activities are off in Settings")
            return false
        }
        levels = []
        var state = state(of: studio)
        if recording {
            state = Self.state(studio: .recording, position: 0, name: studio.name, key: nil, bpm: nil, levels: [], now: Date(), last: nil)
        }
        do {
            let started = try Activity.request(attributes: RecordingActivityAttributes(name: studio.name), content: Self.content(state), pushType: nil)
            activity = started
            lastSent = state
            sentCount = 1
            startedAt = Date()
            watch(started)
            log.info("Recording Live Activity started\(UIApplication.shared.applicationState == .background ? " in the background" : "", privacy: .public)")
            return true
        } catch {
            // Starting needs the app in front, or an intent; becoming active calls reconcile again.
            log.error("Recording Live Activity didn't start: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Notes an end that iOS brought (the eight hours ran out) or that the person did (removed it from the Lock Screen).
    private func watch(_ activity: Activity<RecordingActivityAttributes>) {
        watching?.cancel()
        watching = Task { @MainActor [weak self] in
            for await state in activity.activityStateUpdates {
                guard let self, self.activity?.id == activity.id else { return }
                switch state {
                case .ended, .dismissed:
                    self.endedOutside(removed: state == .dismissed)
                    return
                default:
                    continue
                }
            }
        }
    }

    private func endedOutside(removed: Bool) {
        let hours = startedAt.map { Date().timeIntervalSince($0) / 3600 } ?? 0
        log.info("Recording Live Activity \(removed ? "removed by the person" : "ended by iOS", privacy: .public) after \(String(format: "%.1f", hours), privacy: .public) h")
        activity = nil
        lastSent = nil
        startedAt = nil
        meter?.cancel()
        meter = nil
        if removed { removedFor = model?.studio?.recordingID }
        reconcile()
    }

    /// Replaces an activity that has run for `renewAge`, the new one first, so that the recording is never without one.
    private func renewIfOld() {
        guard let old = activity, let startedAt, Date().timeIntervalSince(startedAt) >= Self.renewAge, let studio = model?.studio,
              Self.recording(studio.state) || studio.state == .playing else { return }
        let previous = (lastSent, startedAt, sentCount)
        activity = nil
        guard start(studio) else {
            activity = old
            (lastSent, self.startedAt, sentCount) = previous
            watch(old)
            return
        }
        log.info("Recording Live Activity replaced after \(String(format: "%.1f", Date().timeIntervalSince(startedAt) / 3600), privacy: .public) h")
        Task { @MainActor in await old.end(nil, dismissalPolicy: .immediate) }
    }

    private func send(_ state: State) {
        guard let activity, state != lastSent else { return }
        lastSent = state
        sentCount += 1
        log.debug("Recording Live Activity update \(self.sentCount): \(state.running ? "running" : "paused", privacy: .public) at \(String(format: "%.1f", state.elapsed), privacy: .public) s")
        Task { @MainActor in await activity.update(Self.content(state)) }
    }

    /// `keepingRemoval` keeps a removal from the Lock Screen in force, for an end while the screen stays up.
    private func end(keepingRemoval: Bool = false) {
        meter?.cancel()
        meter = nil
        starting = false
        pausedByButton = false
        if !keepingRemoval { removedFor = nil }
        guard let activity else { return }
        watching?.cancel()
        watching = nil
        let final = lastSent
        self.activity = nil
        lastSent = nil
        startedAt = nil
        levels = []
        Task { @MainActor in await activity.end(final.map(Self.content), dismissalPolicy: .immediate) }
        log.info("Recording Live Activity ended")
    }

    /// Ends activities left from an earlier launch that quit while recording.
    private func endAll() {
        for activity in Activity<RecordingActivityAttributes>.activities {
            Task { @MainActor in await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }

    private func movedToBackground(_ background: Bool) {
        inBackground = background
        if forced { holdBackgroundTime(background) }
        // The playhead may have moved while paused, by a seek on the screen.
        if background { reconcile() } else { updateMeter() }
    }

    private func holdBackgroundTime(_ hold: Bool) {
        if hold, keepAlive == .invalid {
            keepAlive = UIApplication.shared.beginBackgroundTask(withName: "Recording Live Activity check") { [weak self] in
                MainActor.assumeIsolated { self?.holdBackgroundTime(false) }
            }
        } else if !hold, keepAlive != .invalid {
            UIApplication.shared.endBackgroundTask(keepAlive)
            keepAlive = .invalid
        }
    }

    /// Samples the level `barCount` times a second and sends the bars once a second, while the app is in the
    /// background and the time runs.
    private func updateMeter() {
        let wanted = activity != nil && inBackground && lastSent?.running == true
        guard wanted else {
            meter?.cancel()
            meter = nil
            // Bars from before a pause would show for a second after the time runs again.
            levels = []
            return
        }
        guard meter == nil else { return }
        meter = Task { @MainActor [weak self] in
            // Deadlines rather than plain sleeps, since iOS stretches each sleep of a background app.
            let clock = ContinuousClock()
            let step = Duration.seconds(Self.levelInterval / Double(Self.barCount))
            var next = clock.now
            var lastSend = clock.now
            var samples: [Double] = []
            while !Task.isCancelled {
                next = max(next.advanced(by: step), clock.now)
                try? await Task.sleep(until: next, tolerance: .milliseconds(20), clock: clock)
                guard !Task.isCancelled, let self, let studio = self.model?.studio else { return }
                samples = Array((samples + [Double(studio.level)]).suffix(Self.barCount))
                guard clock.now - lastSend >= .seconds(Self.levelInterval * 0.95) else { continue }
                lastSend = clock.now
                self.levels = samples
                self.send(self.state(of: studio))
            }
        }
    }
}

extension RecordingHeard {
    init(_ kind: SoundKind) {
        switch kind {
        case .music: self = .music
        case .speech: self = .speech
        case .noise: self = .noise
        case .silence: self = .silence
        }
    }
}

private extension RecordingAnalysis {
    /// The cells of `range`, with the same sensitivity, so that `kinds()` sorts only them.
    func cells(_ range: Range<Int>) -> RecordingAnalysis {
        let count = min(levels.count, music.count, speech.count, silence.count)
        let range = range.clamped(to: 0 ..< count)
        var part = RecordingAnalysis(rate: rate)
        part.sensitivity = sensitivity
        part.levels = Array(levels[range])
        part.music = Array(music[range])
        part.speech = Array(speech[range])
        part.silence = Array(silence[range])
        return part
    }
}
