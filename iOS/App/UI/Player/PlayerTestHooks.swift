import SwiftUI
import UIKit

/// Launch arguments that put the player face in one state for UI tests and screenshots. They only work together with
/// `--mock`, so a real launch never reads them.
///
///     --title=below|cover|top|grooves   --page-turn=slide|tilt|zoom|flip   --seek=40   --shift=2   --relatives   --suggest=3   --loop=10-20
///     --repeat   --speed=0.9   --mute=vocals,drums   --solo=vocals   --volume=bass:0.8   --paused   --hot   --keep=key,tempo,instruments
///     --key-row-awake (the key row under the title fully shown, as while a finger is on it)
///     --share=0.6   --share-failed   --tracks   --flip=0.4   --activity=copying|failed|tv   --notes   --transcribing=0.4
///     --transcribe-failed=model|separation|copy|download|mac|memory|unreadable|error   --transcribe-separating=0.4
///     --transcribe-place=here|mac   --transcribed   --slow-notes=6   --skip-buttons=seconds|songs
///     --test-background-task[=gpu]   --test-background-expire=3   --test-background-gpu-refused (BackgroundWork)
///     --notes=guitar|bass|piano|empty   --notes-view=tab|sheet|chords|roll   --capo=2
///     --zoom=3   --loop-start=10   --wave-style=matrix   --wave-fps   --lyrics-unavailable   --lyrics-full   --pinch=1.2   --no-cover   --dock
///     --cover-tone=grey|bright (every mock cover a mid grey or almost white)   --chords-hidden   --lyrics-capo=2
///     --lyrics-writing=0.4 (-1 before the progress is known)   --lyrics-write-failed   --mock-write (MockLyrics writes every song by ear)
///     --volume-ring=40 (the ring around Play as while a finger slides on it, that many points above where it landed)
///     --long-lyrics (the mock lyrics three times over)   --zoom-hold=0.5 (the zoom between the disc and the full screen
///     lyrics held part of the way, with --scenario=lyrics)   --zoom-demo (zooms in and out twice, for a recording)
///     --slide-hold=-120 (the title and the record held where a finger slid them, in points)
///     --slide-down-hold=60 (the record held where a finger slid it down, in points, with the lyrics peeking in; past
///     40 the lyrics would open when the finger lifts)   --slide-down-demo (a short slide down that springs back and a
///     longer one that opens the lyrics, twice, for a recording)
///     --ring-open=0.35 (the ring of keys held open that far, with its ends eaten away; -0.35 opens it on the left,
///     and `,0` after the value smears the ends as for a slow slide instead of a fly-off)
@MainActor
enum PlayerTestHooks {
    private static let arguments = ProcessInfo.processInfo.arguments
    static var active: Bool { arguments.contains("--mock") }

    private static func value(_ name: String) -> String? {
        guard active else { return nil }
        return arguments.first { $0.hasPrefix("--\(name)=") }.map { String($0.dropFirst(name.count + 3)) }
    }

    static var opensTiming: Bool { flag("lyrics-timing-open") }
    static var volumeRise: CGFloat? { value("volume-ring").flatMap(Double.init).map { CGFloat($0) } }

    private static func flag(_ name: String) -> Bool { active && arguments.contains("--\(name)") }

    /// `on the CPU` once a model's window moved to the CPU, and the windows of the slow mock transcription that ended
    /// in the background, for the UI tests of Transcribe in the background.
    static var computeValue: String? {
        guard active else { return nil }
        let windows = MockNotes.backgroundWindows.withLock { $0 }
        let parts = [ModelCompute.cpuMoves > 0 ? "on the CPU" : nil, windows > 0 ? "\(windows) in the background" : nil]
        let value = parts.compactMap(\.self).joined(separator: ", ")
        return value.isEmpty ? nil : value
    }

    static func apply(model: AppModel, ui: PlayerUI) async {
        guard active else { return }
        if let place = value("title").flatMap(SongTitlePlace.init(rawValue:)) { model.settings.songTitle = place }
        if let style = value("page-turn").flatMap(PageTurnStyle.init(rawValue:)) { model.settings.pageTurn = style }
        if let pair = value("skip-buttons").flatMap(SkipButtons.init(rawValue:)) { model.settings.skipButtons = pair }

        // The mock song starts in a task of its own, so wait for it before changing it.
        let player = model.player
        for _ in 0 ..< 60 where player.song == nil {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard player.song != nil else { return }

        if let seconds = value("seek").flatMap(Double.init) { player.seek(to: seconds) }
        if let shift = value("shift").flatMap(Int.init) { player.setSemitones(shift) }
        if flag("relatives") { ui.ringRelatives = true }
        if let loop = value("loop") {
            let ends = loop.split(separator: "-").compactMap { Double($0) }
            if ends.count == 2, ends[0] < ends[1] { player.setLoop(ends[0] ... ends[1]) }
        }
        if flag("repeat") { player.repeatSong = true }
        if let speed = value("speed").flatMap(Double.init) { player.setSpeed(speed) }
        for name in value("mute")?.split(separator: ",") ?? [] {
            if let stem = stem(named: String(name)) { player.setVolume(0, of: stem) }
        }
        for pair in value("volume")?.split(separator: ",") ?? [] {
            let parts = pair.split(separator: ":")
            if parts.count == 2, let stem = stem(named: String(parts[0])), let volume = Float(parts[1]) { player.setVolume(volume, of: stem) }
        }
        if let stem = value("solo").flatMap(stem(named:)) { player.solo(stem) }
        // `--keep=key,tempo,instruments` turns those keep toggles on, after the changes above.
        let keeps = value("keep")?.split(separator: ",") ?? []
        if keeps.contains("key") { player.toggleKeepKey() }
        if keeps.contains("tempo") { player.toggleKeepTempo() }
        if keeps.contains("instruments") { player.toggleKeepInstruments() }
        if flag("key-row-awake") { ui.keyRowAwake = true }
        if flag("paused"), player.isPlaying { player.togglePlay() }
        if flag("hot") { ui.hot = true }
        if let share = value("share").flatMap(Double.init) {
            ui.frozenShare = true
            ui.share = .rendering(share)
        }
        if flag("share-failed") {
            ui.frozenShare = true
            ui.share = .failed
        }
        // The disc turned over to the songs of the album; `--flip=0.4` holds the turn there for a screenshot (DiscFlip).
        if flag("tracks") { model.discFace = .tracks }
        switch value("activity") {
        case "copying": player.setActivity(.init(title: "Copying", progress: 0.4))
        case "failed": player.setActivity(.init(title: player.song?.title ?? "", progress: nil, failed: true))
        case "tv": player.setActivity(.init(title: "Living Room not reachable", progress: nil, failed: true))
        default: break
        }
        // `--on-tv`, with `--mock-tv`: the song plays on the TV, whose volume the ring shows.
        if flag("on-tv") {
            player.setStreaming(true)
            player.streamOutput = .tv
        }
        if let progress = value("transcribing").flatMap(Double.init) { ui.transcribe = .working(progress) }
        if let progress = value("transcribe-separating").flatMap(Double.init) { ui.transcribe = .separating(progress) }
        // `--transcribe-failed=model|separation|copy|download|mac|memory|unreadable|error`; the bare flag shows the model one.
        switch value("transcribe-failed") ?? (flag("transcribe-failed") ? "model" : nil) {
        case "model": ui.transcribe = .failed(.modelMissing)
        case "separation": ui.transcribe = .failed(.notSeparated)
        case "copy": ui.transcribe = .failed(.notCopied)
        case "download": ui.transcribe = .failed(.downloadFailed)
        case "mac": ui.transcribe = .failed(.macUnreachable)
        case "memory": ui.transcribe = .failed(.memory)
        case "unreadable": ui.transcribe = .failed(TranscribeButton.failure(for: TranscriptionError(message: "The song can't be decoded")))
        // The Core ML error that a refused GPU gives, which the pill never shows.
        case "error": ui.transcribe = .failed(TranscribeButton.failure(for: NSError(domain: "com.apple.CoreML", code: 0, userInfo: [
                NSLocalizedDescriptionKey: "Unable to compute the prediction using a neural network model. It can be an invalid input data or broken/unsupported model (error code: -1).",
            ])))
        default: break
        }
        // `--transcribe-place=here|mac`: the device line of a Transcribe that works (with `--transcribing`), on this
        // device as a background job (Muskey has to stay open unless `--test-background-task` stands for a granted task),
        // or on a Mac named Studio.
        switch value("transcribe-place") {
        case "here":
            ui.transcribePlace = .here
            if let song = player.song { ui.transcribeJob = model.background.begin(.notes, key: song.id, song: song.title, step: "Notes") }
        case "mac":
            ui.transcribePlace = .mac(model.mac?.macs.first ?? MacInfo(id: "studio", name: "Studio", addresses: [], port: 0, key: "", https: false))
        default: break
        }
        // `--transcribed`: the notes of the instrument that plays alone (or vocals) were transcribed, for the loop when
        // there is one.
        if flag("transcribed"), let notes = try? await MockNotes().transcribe(URL(filePath: "/dev/null"), stem: .vocals, range: nil, progress: { _ in }) {
            let alone = player.shownStems.filter { (player.volumes[$0] ?? 1) > 0.01 }
            ui.transcriptions[TranscriptionKey(stem: alone.count == 1 ? alone[0] : .vocals, range: player.loop)] = notes
        }
        if flag("notes"), let notes = try? await MockNotes().transcribe(URL(filePath: "/dev/null"), stem: .vocals, range: nil, progress: { _ in }) {
            ui.notes = NotesSheet(stem: .vocals, notes: notes)
        }
        // `--notes=guitar|bass|piano|vocals` opens the notes screen on MockNotesScore's part, in the view of
        // `--notes-view=tab|sheet|chords|roll` and with `--capo=2`; `--notes=empty` opens it with no notes.
        if let name = value("notes"), let song = player.song {
            let stem = stem(named: name) ?? .guitar
            if let view = value("notes-view").flatMap(NotesScreenView.init(rawValue:)) { NotesScreenView.remember(view, for: stem) }
            NotesCapoStore.set(value("capo").flatMap(Int.init) ?? 0, for: song.id)
            let notes = name == "empty" ? [] : MockNotesScore.notes(for: stem, duration: player.duration, bpm: song.bpm ?? 96)
            ui.notes = NotesSheet(stem: stem, notes: notes)
        }
        if let zoom = value("zoom").flatMap(Double.init) {
            // The waveform loads its bars when it appears, which resets the zoom.
            try? await Task.sleep(for: .milliseconds(400))
            ui.wave.setZoom(zoom, animated: false)
        }
        if let start = value("loop-start").flatMap(Double.init) {
            // A loop started with the Loop button and not ended yet. Loading the bars clears it, as it does the zoom.
            try? await Task.sleep(for: .milliseconds(400))
            ui.wave.loopStart = start
        }
        // `--chords-hidden` hides the chords over the lyrics with the Chords pill, and `--lyrics-capo=2` puts the capo on
        // the second fret.
        model.lyricsChords.shown = !flag("chords-hidden")
        if let capo = value("lyrics-capo").flatMap(Int.init), let song = player.song { NotesCapoStore.set(capo, for: song.id) }
        // `--lyrics-timing=0.5` moves the lines of the lyrics half a second later, and `--lyrics-timing-open` opens the
        // row that moves them.
        if let shift = value("lyrics-timing").flatMap(Double.init) {
            Task { @MainActor in
                for _ in 0 ..< 30 {
                    if case .ready = model.lyrics { break }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                model.setLyricsShift(shift)
            }
        }
        if flag("dock") { model.dockOpen = true }
        if let scale = value("pinch").flatMap(Double.init) { ui.pinch = scale }
        if flag("lyrics-full") {
            model.discFace = .lyrics
            ui.lyricsFull = true
        }
        // `--ring-open=0.35` holds the ring of keys open as a record that slides or flies sideways opens it (RingPose):
        // a part of half a turn gone on each side of the record, from 0 whole to 1 gone, with the band thinned to a
        // line and the ends eaten away (RingArc), while the record stays in place. Its look can then be screenshot
        // without timing a swipe. A positive value opens the gap on the right, as a skip to the previous song does, and
        // a negative one on the left, as a skip to the next song does. A second value after a comma is how fast the
        // record moves (`RingPose.motion`), from 0 for a slow slide to 1 for the fastest of a fly-off, which is what
        // the bare flag shows: `--ring-open=-0.5,0`.
        if let hold = value("ring-open") {
            let parts = hold.split(separator: ",").compactMap { Double($0) }
            if let open = parts.first {
                ui.ringHold = RingPose(open: min(1, abs(open)), side: open < 0 ? -1 : 1, band: RingPose.line,
                                       motion: parts.count > 1 ? min(1, max(0, parts[1])) : 1)
            }
        }
        if let slide = value("slide-hold").flatMap(Double.init) {
            // After the face has laid out, so that the fade is worked out against its width.
            try? await Task.sleep(for: .milliseconds(300))
            ui.drag = SkipDrag(x: slide)
        }
        if let pull = value("slide-down-hold").flatMap(Double.init), let target = ui.slideDown(of: model, pad: nil) {
            // The same call that a finger makes, so the threshold and its look are the real ones.
            ui.pullChanged(pull, peeks: target == .disc)
        }
        if flag("slide-down-demo") {
            // Slides the record down short of the threshold and lets it spring back, then past it and lets the lyrics
            // open, then brings the record back, twice, for recordings of the slide.
            for _ in 0 ..< 2 {
                try? await Task.sleep(for: .seconds(1.5))
                await slideDown(to: 30, ui: ui)
                ui.pullBack()
                try? await Task.sleep(for: .seconds(1.5))
                await slideDown(to: 90, ui: ui)
                ui.slidDown(of: model, pad: nil)
                try? await Task.sleep(for: .seconds(2))
                ui.showDiscFace(.record, of: model)
            }
        }
        if let hold = value("zoom-hold").flatMap(Double.init) {
            model.discFace = .lyrics
            ui.zoomHold = hold
        }
        if flag("zoom-demo") {
            // Zooms into the full screen lyrics and back out, twice, for recordings of the zoom.
            model.discFace = .lyrics
            for _ in 0 ..< 2 {
                try? await Task.sleep(for: .seconds(2.5))
                ui.setLyricsFull(true)
                try? await Task.sleep(for: .seconds(2.5))
                ui.setLyricsFull(false)
            }
        }
        let writing = value("lyrics-writing").flatMap(Double.init)
        if flag("lyrics-unavailable") || flag("lyrics-write-failed") || writing != nil {
            // Mock lyrics answer 200 ms after the song opens, and a busy launch can open it late, so the state is set
            // once they did, within 5 seconds.
            for _ in 0 ..< 50 {
                if model.lyrics != .none, model.lyrics != .loading { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            // A mock write started by `--mock-write` would replace the state.
            model.lyricsWrite?.task.cancel()
            model.lyricsWrite = nil
            model.lyrics = writing.map { .writing($0 < 0 ? nil : $0) } ?? (flag("lyrics-write-failed") ? .writeFailed : .unavailable)
        }
        if let shift = value("suggest").flatMap(Int.init) {
            // Voice range detection works out its suggestion again once a changed key is saved, a second after the change.
            try? await Task.sleep(for: .milliseconds(1500))
            model.suggestedShift = shift
        }
    }

    /// A finger that slides the record down to `end` points over half a second, slowing down at the end, and rests
    /// there a moment.
    private static func slideDown(to end: CGFloat, ui: PlayerUI) async {
        let steps = 30
        for step in 1 ... steps {
            let u = CGFloat(step) / CGFloat(steps)
            ui.pullChanged(end * (1 - (1 - u) * (1 - u)), peeks: true)
            try? await Task.sleep(for: .milliseconds(16))
        }
        try? await Task.sleep(for: .milliseconds(250))
    }

    private static func stem(named name: String) -> Stem? {
        Stem.allCases.first { $0.name.lowercased() == name.lowercased() }
    }

    /// Mocks have no artwork, so each album gets a made-up cover of soft colour fields, for the glow and the label.
    static func mockCover(for song: Song) -> UIImage? {
        guard active, !flag("no-cover") else { return nil }
        if let tone = MockServices.toneCover(side: 600) { return tone }
        var hash: UInt64 = 1_469_598_103_934_665_603
        for byte in song.albumID.utf8 { hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211 }
        let hue = Double(hash % 360)
        let size = CGSize(width: 600, height: 600)
        return UIGraphicsImageRenderer(size: size).image { renderer in
            let context = renderer.cgContext
            let colors = [Theme.oklch(0.42, 0.09, hue).cgColor, Theme.oklch(0.7, 0.12, (hue + 40).truncatingRemainder(dividingBy: 360)).cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            }
            Theme.oklch(0.86, 0.1, (hue + 200).truncatingRemainder(dividingBy: 360), 0.75).setFill()
            context.fillEllipse(in: CGRect(x: 330, y: 70, width: 200, height: 200))
            Theme.oklch(0.25, 0.05, hue, 0.55).setFill()
            context.fill(CGRect(x: 0, y: 400, width: size.width, height: 200))
            Theme.oklch(0.95, 0.03, hue, 0.35).setStroke()
            context.setLineWidth(6)
            for i in 0 ..< 5 {
                let y = 430 + CGFloat(i) * 32
                context.move(to: CGPoint(x: 0, y: y))
                context.addCurve(to: CGPoint(x: size.width, y: y - 20), control1: CGPoint(x: 200, y: y - 40), control2: CGPoint(x: 400, y: y + 30))
            }
            context.strokePath()
        }
    }
}
