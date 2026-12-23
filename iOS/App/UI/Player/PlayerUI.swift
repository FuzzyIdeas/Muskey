import SwiftUI
import UIKit

/// State of the player face that only the screen needs: how the ring names its keys, the spin of the record, Share,
/// the dock, Transcribe and the notes. The song's own state lives in `Player`.
@MainActor @Observable
final class PlayerUI {
    /// The ring shows the relatives of its keys, after a flick.
    var ringRelatives = false
    /// The key that plays is named in the other mode, since it was picked while the ring showed the relatives. The
    /// notes are the same; only the name changes.
    var relative = false
    /// The key row under the title shows at full size and opacity, from a touch on one of its buttons until 3 seconds
    /// after the last touch ends (`KeyStepRow`).
    var keyRowAwake = false
    @ObservationIgnored private var keyRowSleep: Task<Void, Never>?
    /// The turn of the record, kept across pauses.
    var spin = RecordSpin()
    /// A finger is on the record, which dims and blurs the cover more.
    var hot = false
    var share: ShareState = .idle
    /// How far the dock is open, from 0 for the floating transport to 1 for the sheet of tempo and instruments.
    var dock: CGFloat = 0
    var transcribe: TranscribeState = .idle
    /// Transcribe as a pill beside Instruments instead of the wide button under them, once the wide one was seen in
    /// the dock three times. The pill opens the wide button, which then shows until the dock opens again.
    var transcribePill = false
    /// The wide Transcribe button, as long as it isn't a pill, it has progress or a failure to show, the song has
    /// notes transcribed, which it opens, or one instrument with notes plays alone, which it would transcribe.
    func transcribeWide(volumes: [Stem: Float], shown: [Stem] = Stem.displayOrder) -> Bool {
        !transcribePill || transcribe != .idle || !transcriptions.isEmpty || Stem.transcribeTarget(volumes: volumes, shown: shown) != nil
    }
    @ObservationIgnored var transcribeTask: Task<Void, Never>?
    /// The device that transcribes, while Transcribe works.
    var transcribePlace: WorkPlace?
    /// Transcribe on this device, as a job that a continued processing task keeps going in the background.
    var transcribeJob: BackgroundWork.Job?
    /// The notes transcribed for the song that plays, by instrument and part, which Transcribe opens instead of
    /// transcribing them again.
    var transcriptions: [TranscriptionKey: [Note]] = [:]
    /// Transcribed notes, shown in place of the record.
    var notes: NotesSheet?
    /// The waveform's bars, zoom and touches.
    let wave = WaveModel()
    var cover: UIImage?
    var glow: (vivid: Color, average: Color)?
    /// The last skip made with a swipe or a double tap, while its title and record are still on their way.
    var flight: SkipFlight?
    /// A finger slides the title or the record sideways, and both follow it (`SkipDrag`).
    var drag = SkipDrag()
    /// The distance from the middle of the player face to its edge, where a title and a record that a finger slides
    /// have faded away.
    @ObservationIgnored var reach: CGFloat = 200
    /// A slide past this part of `reach` skips when the finger lifts, unless the finger is on its way back.
    static let skipFade = 0.3
    @ObservationIgnored private var armed = false
    /// A finger slides the record down, and the lyrics peek in from above (`LyricsPull`).
    var pull = LyricsPull()
    /// A slide down on the record brings the lyrics. Off on the tour's Gestures card, whose made-up songs have none.
    @ObservationIgnored var slideOpensLyrics = true
    /// Counts the changes to the slide down, so that a pause that ends one only ends the one that it was started for.
    @ObservationIgnored private var pullRun = 0
    /// A finger slides the record sideways or down, or it springs back after one, so it is drawn over the ring.
    var recordRaised: Bool { drag.active || pull.held }
    @ObservationIgnored private var flights = 0
    /// The lyrics fill the room of the disc in a rectangle, without the ring, after a pinch out on the lyrics face.
    var lyricsFull = false
    /// How many times a finger held a line of the lyrics until it was sung, which the tour ticks.
    var linesTimed = 0
    /// The scale that a pinch shows on the lyrics while it lasts, already held within its limits: above 1 the lyrics on
    /// the disc grow towards the full screen, below 1 the full screen lyrics shrink back towards the disc. Both grow
    /// around the line in the middle, as the zoom between them does (LyricsZoom).
    var pinch: CGFloat = 1
    /// When a pinch last moved, so that the ring and the swipe on the lyrics ignore the fingers of a pinch.
    @ObservationIgnored var lastPinch: Date?
    /// How many views show the lyrics now with their timing in the top row: the disc, the full screen or beside the
    /// record. The rail and the songs card have it over their lyrics.
    var lyricsViews = 0
    /// The line of the lyrics at the height where they keep the current line, kept up to date while they scroll. The
    /// zoom between the disc and the full screen is anchored on it.
    @ObservationIgnored var lyricsLine: Int?
    /// When a finger last dragged over the lyrics on the disc. A swipe that sends the lyrics away lifts the finger over
    /// a line, which would otherwise play from that line, or over the credit, which would open its site.
    @ObservationIgnored var lyricsDraggedAt: Date?
    var lyricsJustDragged: Bool { lyricsDraggedAt.map { Date().timeIntervalSince($0) < 0.4 } ?? false }
    /// The last step of a button in the row under tall lyrics, and how to take it back.
    @ObservationIgnored private var rowPress: (at: Date, undo: () -> Void)?

    func rowPressed(undo: @escaping () -> Void) { rowPress = (.now, undo) }

    /// Takes back the step that a touch made as it landed, before it turned into a swipe.
    func undoRowPress(since: Date) {
        if let rowPress, rowPress.at >= since { rowPress.undo() }
        rowPress = nil
    }

    /// The line that the lyrics which a zoom brings in open on, until the zoom ends. Lyrics shown any other way open on
    /// the current line.
    @ObservationIgnored var zoomLine: Int?
    @ObservationIgnored private var zoomRun = 0
    /// The square of the lyrics on the disc, in the room that the disc and the full screen lyrics share, where the
    /// zoom between them starts or ends.
    @ObservationIgnored var discLyricsFrame: CGRect?
    /// Where the current line of the lyrics beside the record starts, which the zoom keeps in place, or nil on the disc,
    /// where `LyricsLayout.zoomPoint` finds it.
    @ObservationIgnored var discZoomPoint: CGPoint?
    /// The room that the disc and the full screen lyrics share, as it was last laid out.
    @ObservationIgnored var lyricsRoom: CGSize?
    /// The room of the face that a zoom takes away, as it was when the zoom started. The dock is thinner over the full
    /// screen lyrics, so the room changes as soon as a zoom starts, and the face that leaves keeps its own until the end.
    @ObservationIgnored var leavingRoom: CGSize?
    /// Holds the zoom between the disc and the full screen part of the way, for screenshots (`--zoom-hold`).
    var zoomHold: CGFloat?
    /// Holds the ring of keys open part of the way, with the record in place, for screenshots (`--ring-open`).
    var ringHold: RingPose?
    /// Settings that screenshots and UI tests freeze in place (see PlayerTestHooks).
    @ObservationIgnored var frozenShare = false

    // MARK: Key row

    /// A finger went down on a button of the key row under the title (`down`), or lifted from it. The row comes up at
    /// once, and fades back 3 seconds after the last finger lifts.
    func keyRowTouched(_ down: Bool) {
        keyRowSleep?.cancel()
        keyRowSleep = nil
        if down {
            if !keyRowAwake { withAnimation(.easeOut(duration: 0.15)) { keyRowAwake = true } }
            return
        }
        keyRowSleep = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.6)) { self?.keyRowAwake = false }
        }
    }

    // MARK: Record and lyrics

    /// Shows the record or the lyrics. The lyrics come down onto the disc from above and go back up when the record
    /// returns (`HigherPlane`). `tick` is false when the slide that opens the lyrics already ticked at its threshold.
    func showDiscFace(_ face: DiscFace, of model: AppModel, tick: Bool = true) {
        guard model.discFace != face else { return }
        // Without a loaded song there are no lyrics to show.
        if face == .lyrics, model.player.song == nil { return }
        if tick { Haptics.tick() }
        // The record comes back at rest, also when it left a moment ago from where a finger had slid it down.
        if face == .record, pull.held { endPull() }
        model.discFace = face
    }

    /// What a slide down on the record does.
    enum SlideDown {
        /// The lyrics come down onto the disc.
        case disc
        /// The lyrics show beside the record already (sideways on an iPad), so the slide zooms into the full screen
        /// lyrics instead.
        case zoom
    }

    /// What a slide down on the record would do now, or nil when it would do nothing: upright beside the record, the
    /// rail shows the lyrics already. The record only follows a finger that slides it down where the slide does
    /// something, so this answers both.
    func slideDown(of model: AppModel, pad: PadPlayer?) -> SlideDown? {
        guard slideOpensLyrics else { return nil }
        guard pad?.lyricsBeside == true else {
            return model.player.song != nil && model.discFace != .lyrics ? .disc : nil
        }
        guard pad?.upright != true, case .ready = model.lyrics, model.discFace == .lyrics, !lyricsFull else { return nil }
        return .zoom
    }

    /// A slide down on the record that counted: the lyrics come down onto the disc, from wherever the finger left them
    /// peeking in, or the lyrics beside the record zoom into the full screen.
    func slidDown(of model: AppModel, pad: PadPlayer?) {
        switch slideDown(of: model, pad: pad) {
        case .disc:
            // The tick at the threshold already marked a slow slide; a flick that opens the lyrics before it gets its
            // tick now.
            showDiscFace(.lyrics, of: model, tick: !pull.armed)
            guard pull.held else { return }
            // The record keeps the place where the finger left it until it is gone (Disc), so the slide only ends
            // once the lyrics settled.
            pullRun += 1
            let run = pullRun
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(600))
                if pullRun == run { endPull() }
            }
        case .zoom:
            pullBack()
            setLyricsFull(true)
        case nil:
            pullBack()
        }
    }

    // MARK: Slide down

    /// The record follows a finger that slides it down, with more resistance the further it goes, and on the disc the
    /// lyrics peek in from above, where they come from. A tick marks the point past which the lyrics open when the
    /// finger lifts, both ways. `peeks` is false beside the lyrics, where only the record moves.
    func pullChanged(_ dy: CGFloat, peeks: Bool) {
        let y = max(0, dy)
        // A slide that starts upwards, towards the tracks, moves nothing.
        guard y > 0 || pull.held else { return }
        pullRun += 1
        let armed = y > LyricsPull.threshold
        if armed != pull.armed { Haptics.tick() }
        pull = LyricsPull(y: y, armed: armed, peeks: peeks, held: true, releases: pull.releases)
    }

    /// The record and the lyrics that peeked in spring back, after a slide down that was too short and too slow, or
    /// that turned into a slide up. They are drawn as they were until they are back.
    func pullBack() {
        guard pull.held else { return }
        pullRun += 1
        let run = pullRun
        pull = LyricsPull(peeks: pull.peeks, held: true, releases: pull.releases + 1)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            if pullRun == run { endPull() }
        }
    }

    private func endPull() {
        pullRun += 1
        pull = LyricsPull(releases: pull.releases)
    }

    // MARK: Skips

    /// The title and the record follow a finger that slides either of them sideways. On the last song there is no next
    /// one, so they give only a little to the left. A tick marks the point past which the slide skips, both ways.
    func dragChanged(_ dx: CGFloat, of model: AppModel) {
        // With no song on that side, the slide gives only a little.
        let x = (dx < 0 && !model.player.hasNext) || (dx > 0 && !model.player.hasPrevious) ? dx * 0.25 : dx
        drag = SkipDrag(x: x)
        let arm = SkipDrag.fade(x: x, reach: reach) > Self.skipFade && (x > 0 ? model.player.hasPrevious : model.player.hasNext)
        if arm != armed {
            armed = arm
            Haptics.tick()
        }
    }

    /// Far enough, or flicked fast the way of the skip, a slide skips and the title and the record fly on from where the
    /// finger left them. A finger on its way back towards the middle cancels the skip, and they spring back.
    /// `speed` is the finger's sideways speed when it lifted, in points per second.
    func dragEnded(of model: AppModel, speed: CGFloat) {
        let x = drag.x
        let forward = x < 0
        let towards = forward ? -speed : speed
        let fade = SkipDrag.fade(x: x, reach: reach)
        let felt = armed
        armed = false
        guard model.player.song != nil, forward ? model.player.hasNext : model.player.hasPrevious, abs(x) > 8,
              (fade > Self.skipFade && towards > -300) || towards > 600
        else {
            springBack()
            return
        }
        // A flick that skips before the tick gets its tap now.
        if !felt { Haptics.tap() }
        skip(forward: forward, of: model, titleFrom: x, recordFrom: x, speed: max(0, towards), fade: fade)
        drag = SkipDrag()
    }

    /// The title and the record spring back to the middle without a bounce.
    func springBack() {
        armed = false
        guard drag.x != 0 else { return }
        let back = (from: drag.x, at: Date.now)
        drag = SkipDrag(x: 0, back: back)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            if drag.back?.at == back.at { drag = SkipDrag() }
        }
    }

    /// Plays the next or the previous song after a swipe or a double tap, and sends the title and the record flying
    /// (see `SkipFlight`). `titleFrom` and `recordFrom` are where the finger left them. Next on the last song and
    /// Previous on the first one do nothing, so the caller springs back what it dragged.
    /// `speed` is how fast the finger moved the way of the skip when it lifted, in points per second.
    func skip(forward: Bool, of model: AppModel, titleFrom: CGFloat = 0, recordFrom: CGFloat = 0, speed: CGFloat = 0,
              fade: Double = 0) {
        let player = model.player
        guard forward ? player.hasNext : player.hasPrevious else { return }
        fly(forward: forward, of: model, titleFrom: titleFrom, recordFrom: recordFrom, speed: speed, fade: fade) {
            if forward { await player.next() } else { await player.previous() }
        }
    }

    /// Sends the title and the record flying as `skip` does, and runs `play` once they are gone.
    func fly(forward: Bool, of model: AppModel, titleFrom: CGFloat = 0, recordFrom: CGFloat = 0, speed: CGFloat = 0,
             fade: Double = 0, play: @escaping @MainActor () async -> Void) {
        let player = model.player
        guard let song = player.song else { return }
        if !UIAccessibility.isReduceMotionEnabled {
            flights += 1
            // Only one skip back, which is as far as anyone sees: older ones had settled by then.
            let before = self.flight.flatMap { $0.settled ? nil : $0 }
            let flight = SkipFlight(
                id: flights, way: forward ? -1 : 1, clock: FlightClock(leaving: SkipFlight.leaving(speed: speed)),
                title: song.title, artist: song.artist, cover: cover, key: player.originalKey, shift: player.semitones,
                titleFrom: titleFrom, recordFrom: recordFrom, speed: speed, fade: fade,
                before: before.map { [$0.alone] } ?? [], beforeAt: before?.clock.elapsed ?? 0
            )
            self.flight = flight
            // Once it settled, the record's timeline can stop again while the song is paused. Frames that came late
            // made it take longer than its duration, so it is checked again until it settled, for a few seconds at most.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(flight.duration))
                for _ in 0 ..< 20 where !flight.settled {
                    try? await Task.sleep(for: .milliseconds(200))
                }
                if self.flight?.id == flight.id { self.flight = nil }
            }
        }
        let clock = UIAccessibility.isReduceMotionEnabled ? nil : flight?.clock
        Task { @MainActor in
            // Opening the next song keeps the main thread busy for a few frames. Started once the old title and record
            // are gone, that pause falls where nothing is on screen to stop, rather than right after the finger lifts
            // (see FlightClock).
            if let clock {
                try? await Task.sleep(for: .seconds(clock.leaving))
                clock.opened = .now
            }
            await play()
        }
    }

    // MARK: Full screen lyrics

    /// A finger of a pinch is down, or was lifted a moment ago.
    var pinching: Bool { lastPinch.map { Date().timeIntervalSince($0) < 0.6 } ?? false }

    /// Follows a pinch on the lyrics, without animation, as the fingers move. Past the size that the zoom takes the
    /// lyrics to, they grow or shrink much less, so the zoom that follows the fingers never has to undo much of it.
    func pinchChanged(_ scale: CGFloat) {
        lastPinch = .now
        let k = LyricsLayout.zoomScale
        let shown = lyricsFull
            ? max(0.75, scale >= 1 / k ? min(1, scale) : 1 / k - (1 / k - scale) * 0.4)
            : min(1.3, scale <= k ? max(0.92, scale) : k + (scale - k) * 0.4)
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { pinch = shown }
    }

    /// Ends a pinch: far or fast enough, it opens or closes the full screen lyrics, and otherwise they spring back.
    func pinchEnded(_ scale: CGFloat, velocity: CGFloat) {
        lastPinch = .now
        let opening = !lyricsFull && (scale > 1.15 || (scale > 1.03 && velocity > 0.8))
        let closing = lyricsFull && (scale < 0.88 || (scale < 0.97 && velocity < -0.8))
        if opening || closing {
            setLyricsFull(opening)
        } else {
            withAnimation(.spring(duration: 0.35, bounce: 0.15)) { pinch = 1 }
        }
    }

    /// Zooms into the full screen lyrics or back out to the disc (LyricsZoom), from wherever a pinch left the lyrics.
    /// The zoom eases in and out, fastest in the middle where its blur is strongest, and never bounces, since a bounce
    /// would zoom past the line and back.
    func setLyricsFull(_ full: Bool) {
        Haptics.flip()
        zoomLine = lyricsLine
        leavingRoom = lyricsRoom
        zoomRun += 1
        let run = zoomRun
        withAnimation(.timingCurve(0.42, 0, 0.2, 1, duration: 0.52)) {
            lyricsFull = full
            pinch = 1
        } completion: { [weak self] in
            guard let self, self.zoomRun == run else { return }
            self.zoomLine = nil
            self.leavingRoom = nil
        }
    }

    // MARK: Tracks

    /// Turns the disc over to the songs of the album, artist or list that the song plays from, or back to the record.
    /// An empty list leaves the record in place.
    func showTracks(_ shown: Bool, of model: AppModel) {
        guard (model.discFace == .tracks) != shown else { return }
        if shown, !TrackListDisc.hasSongs(in: model) { return }
        Haptics.flip()
        withAnimation(.spring(duration: 0.3, bounce: 0)) { model.discFace = shown ? .tracks : .record }
    }

    /// A new song starts with the ring in the song's own mode, the record and no notes.
    func songChanged() {
        ringRelatives = false
        relative = false
        notes = nil
        transcribeTask?.cancel()
        transcribe = .idle
        transcribePlace = nil
        transcriptions = [:]
        if !frozenShare { share = .idle }
    }
}

enum ShareState: Equatable {
    case idle
    case rendering(Double)
    case failed
}

enum TranscribeState: Equatable {
    case idle
    case working(Double)
    /// Waiting for the instruments to be separated, with how much of the song is.
    case separating(Double)
    /// Waiting for the Notes model to download.
    case downloading(Double)
    case failed(TranscribeFailure)

    /// Transcribe runs or waits for what it needs, and a tap stops it.
    var busy: Bool {
        switch self {
        case .working, .separating, .downloading: true
        case .idle, .failed: false
        }
    }
}

/// Why Transcribe stopped, shown in a red pill on its button with the action that recovers from it. The pills are
/// short enough for one line on the smallest iPhone; the error itself goes to the log.
enum TranscribeFailure: Equatable, CaseIterable {
    case modelMissing
    case notSeparated
    case notCopied
    case downloadFailed
    /// The Mac that transcribed stopped answering, and the iPhone has no file of the song to transcribe it.
    case macUnreachable
    case memory
    /// The song's file can't be decoded.
    case unreadable
    /// Anything else, on the iPhone or on the Mac.
    case failed

    var text: String {
        switch self {
        case .modelMissing: "Notes model missing"
        case .notSeparated: "Not separated"
        case .notCopied: "Not copied yet"
        case .downloadFailed: "Download failed"
        case .macUnreachable: "Mac not reachable"
        case .memory: "Not enough memory"
        case .unreadable: "Song unreadable"
        case .failed: "Transcribe failed"
        }
    }

    /// The button beside the pill, nil when nothing on the iPhone recovers from it.
    var action: String? {
        switch self {
        case .modelMissing: "Download"
        case .notCopied, .unreadable: nil
        case .notSeparated, .downloadFailed, .macUnreachable, .memory, .failed: "Retry"
        }
    }
}

/// The instrument and the part of the song that notes were transcribed for: the whole song, or a loop, to the
/// hundredth of a second.
struct TranscriptionKey: Hashable {
    var stem: Stem
    var from: Int?
    var to: Int?

    init(stem: Stem, range: ClosedRange<TimeInterval>?) {
        self.stem = stem
        from = range.map { Int(($0.lowerBound * 100).rounded()) }
        to = range.map { Int(($0.upperBound * 100).rounded()) }
    }
}

/// The notes of one instrument, which take the record's place.
struct NotesSheet: Equatable {
    var stem: Stem
    var notes: [Note]
}
