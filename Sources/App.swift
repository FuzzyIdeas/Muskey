import Accelerate
import AppKit
import AVFoundation
import Carbon.HIToolbox
import Combine
import CoreImage
import Network
import os
import ServiceManagement
import SwiftUI
import SystemConfiguration

private let appLog = Logger(subsystem: LOG_SUBSYSTEM, category: "App")

/// Runs Essentia's KeyExtractor again over everything heard so far, once a second, off the IO queue.
final class KeyAnalyzer {
    static let profile = "shaath"
    static let firstEstimateAfter = 4.0

    private let queue = DispatchQueue(label: "muskey.analysis", qos: .userInitiated)
    /// The rate that the samples are read at: the tap's rate, divided by the speed of a song that Muskey Player plays
    /// faster or slower, which brings its key and its tempo back to the song's own.
    private var rate: Double
    private let tapRate: Double
    private var samples: [Float] = []
    private var analyzedCount = 0
    private var peak: Float = 0
    private var finished = false
    private let wavPath: String?

    /// `recordTo` writes everything heard to a mono Float32 WAV on finish, for checking the capture by ear or with another tool.
    init(sampleRate: Double, speed: Double = 1, recordTo wavPath: String? = nil) {
        tapRate = sampleRate
        rate = sampleRate / speed
        self.wavPath = wavPath
        samples.reserveCapacity(Int(sampleRate * 32))
    }

    func append(_ chunk: [Float], update: @escaping (EKResult, Float) -> Void) {
        queue.async { [self] in
            guard !finished else { return }
            samples += chunk
            for sample in chunk { peak = max(peak, abs(sample)) }
            guard samples.count >= Int(rate * Self.firstEstimateAfter), samples.count - analyzedCount >= Int(rate) else { return }
            let result = analyze()
            let peak = peak
            DispatchQueue.main.async { update(result, peak) }
        }
    }

    /// The song plays at another speed: what was heard at the old one is dropped, and the rest is read at the new one.
    func play(at speed: Double) {
        queue.async { [self] in
            guard !finished, rate != tapRate / speed else { return }
            rate = tapRate / speed
            samples.removeAll(keepingCapacity: true)
            analyzedCount = 0
            peak = 0
        }
    }

    /// The final key, the peak, and the tempo of everything heard, which only the final estimate looks for.
    func finish(_ completion: @escaping (EKResult, Float, (bpm: Double, confidence: Float)?) -> Void) {
        queue.async { [self] in
            guard !finished else { return }
            finished = true
            let result = analyze()
            let tempo = peak >= 0.0005 ? TempoDetector.perceived(samples, sourceRate: rate) : nil
            if let wavPath { writeWAV(samples, rate: UInt32(rate.rounded()), to: wavPath) }
            let peak = peak
            DispatchQueue.main.async { completion(result, peak, tempo) }
        }
    }

    private func analyze() -> EKResult {
        analyzedCount = samples.count
        return samples.withUnsafeBufferPointer { ek_key($0.baseAddress, UInt32($0.count), rate, Self.profile) }
    }
}

/// Float32 WAV; `samples` are interleaved when there is more than one channel.
func writeWAV(_ samples: [Float], rate: UInt32, channels: UInt16 = 1, to path: String) {
    var data = Data()
    func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    let bytes = UInt32(samples.count * 4)
    data.append(contentsOf: Array("RIFF".utf8)); put(36 + bytes)
    data.append(contentsOf: Array("WAVEfmt ".utf8)); put(UInt32(16))
    put(UInt16(3)); put(channels); put(rate); put(rate * 4 * UInt32(channels)); put(4 * channels); put(UInt16(32))
    data.append(contentsOf: Array("data".utf8)); put(bytes)
    samples.withUnsafeBytes { data.append(contentsOf: $0) }
    try? data.write(to: URL(fileURLWithPath: path))
}

final class HUDModel: ObservableObject {
    enum Phase { case listening, done, failed, denied, idle }
    @Published var phase: Phase = .listening
    /// The song paused during its listen, which waits for it to play again: the waveform before the key stands still.
    @Published var listenPaused = false
    /// A drag of the HUD would put it in the library if it ended now: the library lights the place where it goes.
    @Published var dockZone = false
    @Published var key: DetectedKey?
    @Published var progress: Double = 0
    // A repeating symbol effect keeps rendering in an ordered-out window, so effects run only while the HUD is up.
    @Published var shown = false

    /// Semitones the pitch change moves the song by; the HUD shows the key that is heard.
    @Published var shift = 0
    /// The picked key is in the other mode than the detected key: from A major, Option-C plays E♭ major and the HUD
    /// shows it as C minor.
    @Published var relative = false
    /// The HUD waits for a key to be picked, and stays up until closed.
    @Published var picking = false
    @Published var pitchFailed = false
    /// A feature that hears other apps was refused System Audio Recording: its control shows the reminder.
    @Published var captureReminder: CaptureFeature?
    var onCaptureSettings: () -> Void = {}
    var onCaptureDismiss: () -> Void = {}
    /// A key is locked, and every song that starts playing gets moved to it. Lock Key shows red only then.
    @Published var keepKey = false
    /// Lock Tempo: every song that starts playing gets the speed that was locked.
    @Published var keepTempo = false
    /// Lock Instruments: every song that starts playing gets the muted instruments and the volumes that were locked.
    @Published var keepInstruments = false
    /// The pointer rested on the lock, or clicked it, and it shows the pill of the three locks.
    @Published var lockHovered = false
    /// K opened the lock, and K, T or I toggles one of the locks for a moment.
    @Published var lockChord = false
    var lockOpen: Bool { lockHovered || lockChord }
    var anyLock: Bool { keepKey || keepTempo || keepInstruments }
    /// The locks that are on, for VoiceOver: `Key, Tempo`, or `Off`.
    var lockedNames: String {
        let names = [keepKey ? "Key" : nil, keepTempo ? "Tempo" : nil, keepInstruments ? "Instruments" : nil].compactMap { $0 }
        return names.isEmpty ? "Off" : names.joined(separator: ", ")
    }
    /// The key that Lock Key moved a new song from, and the key it moved it to: G♯ minor to C minor.
    @Published var moved: KeyMove?
    /// The kept key that a new song is going to. Until the first estimate of the song's own key, the song plays in
    /// that key, and the HUD shows where it is going with a spinner.
    @Published var pending: DetectedKey?
    /// The song that the Mac plays and its cover, for the record beside the key.
    @Published var track: NowPlaying.Track?
    /// The tempo of a song, from a listen or from Noiseblend. It shows while that song plays.
    @Published var tempo: SongTempo?
    var shownTempo: SongTempo? { tempo.flatMap { $0.song == track?.song ? $0 : nil } }
    /// The speed that Muskey Player plays its song at, against the song's own tempo.
    @Published var speed = 1.0
    /// The song plays in Muskey Player, whose speed the tempo keys and the tempo pill change.
    @Published var speedAdjustable = false
    /// The fastest speed of the song that plays: 150 % in Muskey Player, and 100 % for another player's song, which can
    /// only be slowed down.
    @Published var fastestSpeed = 1.5
    /// Muskey had to stop slowing another player's song, which was asked for at this speed. The speed shows in a red
    /// pill with Retry until the slowing works again, the pill is dismissed or another player plays.
    @Published var slowFailed: Double?
    /// How far a slowed song has come back to 100 %, 0 to 1, while the output catches up with the player.
    @Published var tempoReturn: Double?
    var onOpenFile: () -> Void = {}
    /// A click on the key listens to the song again.
    var onRedetect: () -> Void = {}
    var onSeekFraction: (Double) -> Void = { _ in }
    /// A double click on the record starts the song over.
    var onRestart: () -> Void = {}
    /// The pointer is over the record and its time bar, where ← → and 0 move the song.
    @Published var overRecord = false
    var onOpenLocation: () -> Void = {}
    /// Albums: the albums of the music folders as vinyl sleeves, in the glass in place of either style (⌘L).
    var onAlbums: () -> Void = {}
    /// Jump to: a search over the library's songs, albums and artists (J).
    var onJump: () -> Void = {}
    @Published var libraryShown = false
    /// A song of Recents plays from Albums, which closes.
    var onLibraryRecentPlay: (QueueItem) -> Void = { _ in }
    var onLibraryClose: () -> Void = {}
    /// The albums, their riffle and their covers, in their own object so that a riffle redraws only the sleeves.
    let library = MainActor.assumeIsolated { AlbumCabinetModel() }
    /// The microphone records, and the HUD shows the recording in place of either layout.
    @Published var mic: MicState?
    /// The level of the microphone while it records, which only the meter and the strip read.
    let micMeter = MicMeter()
    /// Microphone in Nothing playing, and the microphone hotkey.
    var onMic: () -> Void = {}
    var onMicStop: () -> Void = {}
    var onMicCancel: () -> Void = {}
    var onMicPause: () -> Void = {}
    /// A change of sensitivity, or a part added to the key or left out, while the microphone records.
    var onMicEdit: (RecordingAnalysis) -> Void = { _ in }
    @Published var micHotkey = ""
    /// The HUD sits in the library window, under the vinyl cabinet, which has its own way back to the library.
    @Published var docked = false
    /// What was heard in the recording from the microphone that Muskey Player plays, with its parts under the waveform.
    @Published var recording: RecordingAnalysis?
    /// The times of that recording heard since it was last moved, which its waveform colours as played.
    let recordingHeard = HeardRanges()
    var onRecordingEdit: (RecordingAnalysis) -> Void = { _ in }
    /// A seek would be instant: the stems aren't separated live, the lyrics don't play behind, and the player took
    /// the last seek. The seek keys and their hints exist only then.
    @Published var seekable = false
    /// Why the time bar and the waveform can't move the song, for their tooltips.
    @Published var seekOff = "Seeking is off"
    /// A seek that waits for the stems of the new place, which the time bar and the waveform show as they travel there
    /// and pulse.
    @Published var seekWait: SeekWait?
    /// The key 0 starts the song over in karaoke: the player took the last seek and the lyrics don't play behind.
    @Published var restartable = false
    /// The key, the stems or the tempo is changed, and the song can be saved with the changes.
    @Published var savable = false
    /// A save in progress, which the HUD shows in place of everything else until it ends.
    @Published var saving: SavingState?
    /// A link or a file on a network volume that opens, which takes the HUD until the song plays.
    @Published var opening: OpeningState?
    /// A song plays while another one opens, so its record stays and keeps turning beside the step that runs. It
    /// holds until the song has opened, so a pause doesn't change the layout.
    @Published var openingOverSong = false
    /// The size of the glass when a song started to open over the record of the song that plays, which the glass
    /// keeps until the song has opened.
    @Published var openingGlass: CGSize?
    var onOpenCancel: () -> Void = {}
    var onOpenBackground: () -> Void = {}
    var onOpenRetry: () -> Void = {}
    var onOpenInstall: () -> Void = {}
    /// The song plays, as the record and its tonearm show it. Space changes it before the player reports the change.
    @Published var playing = false
    /// The last play or pause, for the glyph on the record or over the lyrics.
    @Published var playFlash: PlayFlash?
    @Published var artwork: NSImage?
    /// The single card instead of the wide layout. Muskey remembers the layout.
    @Published var card = UserDefaults.standard.string(forKey: "layout") == "card"
    /// The second row of keys, or the inner ring of the card, with the keys in the other mode.
    @Published var relativeKeys = false
    /// Option is held over the keys: they show the other mode.
    @Published var flipped = false
    /// Shift is held over the keys: the sharp and flat keys that a letter with Shift picks stand out.
    @Published var accidentals = false
    /// The card shows the keyboard shortcuts in place of the record and its keys.
    @Published var shortcuts = false
    /// The lyrics of the song in place of the key in the wide layout, and in place of the record on the card.
    @Published var lyricsShown = false
    /// Karaoke: the lyrics large, in a glass as tall as the screen, for singing along, with the vocals muted when
    /// Settings has it (Return while the lyrics show).
    @Published var lyricsFocus = false
    /// The backspins that the output played when it stepped back in the song, for the records to turn back with them.
    @Published var rewinds = 0
    /// A new song that the stems or the lyrics delay play only seconds later: from when it started to when it is heard.
    @Published var songArriving: ClosedRange<Date>?
    /// The size of the glass when the song changed under a HUD with a key. The listen of the new song shows no key
    /// until its first estimate, and the glass keeps this size until then, so the record stays under the pointer.
    @Published var heldGlass: CGSize?
    /// The HUD takes keys: the pointer is over it, or it has the keyboard. The key hints are faint otherwise, since the
    /// keys do nothing then, but they keep their place and some weight in the layout.
    @Published var keysActive = false
    /// The hints are already lighter than the buttons, so 0.45 of that comes close to the buttons that FocusDim dims.
    var hintsOpacity: Double { keysActive ? 1 : 0.45 }
    /// The pointer is over the key at the top of karaoke, which shows the key row in its place.
    @Published var karaokeKeys = false
    /// The pointer is over the cover in the middle of karaoke's record, which shows the instruments and vocals.
    @Published var karaokeStems = false
    /// The height of the visible part of the screen that the HUD is on, which the large lyrics never outgrow.
    @Published var screenHeight: CGFloat = 900
    /// Where the glass is in the panel, in points from its top left corner, for keeping it on the screen.
    @Published var glassFrame: CGRect = .zero
    @Published var lyrics: LyricsState = .none
    /// The line of the lyrics sung now.
    @Published var lyricLine: Int?
    /// The speech model that times lyrics without times is downloading.
    @Published var lyricsDownloading = false
    /// The Fix timing pill over lyrics with times, nil for other lyrics.
    @Published var lyricsTiming: LyricsTimingFix?
    /// The seconds that lyrics with times show moved by, from the Fix timing pill.
    @Published var lyricsShift = 0.0
    /// A fit or a shift is kept for the song whose lyrics show.
    @Published var lyricsTimingKept = false
    /// Renders show the Fix timing pill as the pointer over it shows it.
    var lyricsTimingHover = false
    var onLyricsTiming: () -> Void = {}
    var onLyricsTimingDismiss: () -> Void = {}
    var onLyricsNudge: (Double) -> Void = { _ in }
    var onLyricsForget: () -> Void = {}
    var timingPill: LyricsTimingPill? {
        lyricsTiming.map {
            LyricsTimingPill(fix: $0, shift: lyricsShift, kept: lyricsTimingKept, press: onLyricsTiming, dismiss: onLyricsTimingDismiss,
                             nudge: onLyricsNudge, forget: onLyricsForget, hover: lyricsTimingHover)
        }
    }
    /// Whisper listens to a song that LRCLIB has no lyrics for, and writes them.
    @Published var lyricsWriting = false
    /// Whisper skips the part of the song that plays, since it was transcribed in an earlier play.
    @Published var lyricsSkipped = false
    /// Seconds until the song steps back 30 seconds, so the lines that Whisper writes come before they are sung.
    @Published var lyricsWaiting: Int?
    /// Karaoke's countdown while the vocals are separated, before the song rewinds or starts over.
    @Published var karaokeCountdown: KaraokeCountdown?

    /// The model that separates the stems is on the Mac, so the HUD offers to separate the song.
    @Published var stemsAvailable = false
    /// Stems that don't play. While any is muted, the Mac plays the other stems a few seconds behind the song.
    @Published var stemsMuted: Set<Stem> = []
    /// Changes when the HUD swaps the live stems for the accurate ones, or back, so that the halos are drawn again.
    @Published var stemsLayout = 0
    /// The stems are separated and played, while any is muted and while the HUD shows them after that.
    @Published var stemsEngaged = false
    /// What the stems wait for after a stem is muted, while the song still plays whole.
    @Published var stemsProgress: StemsProgress?
    /// The stems couldn't be separated, and every stem plays again.
    @Published var stemsFailed = false
    /// How loud each stem plays, in their own object so that the meters redraw without the rest of the HUD.
    let stemMeters = StemMeters()
    /// The scroll over the tempo or a stem.
    let scroll = ScrollFeel()
    /// Where a scroll over the time bar moves the song, from 0 to 1, shown on the bar until the player reports it.
    @Published var scrub: Double?
    /// The volume of each stem that a scroll over it set, from 0 to 1.5. A stem that isn't in it plays at 1.
    @Published var stemVolumes: [Stem: Double] = [:]
    /// A stem is muted, or plays louder or softer than the others, so the stems play in place of the song.
    var stemsAdjusted: Bool { !stemsMuted.isEmpty || !stemVolumes.isEmpty }
    /// The stems show in place of the Separate instruments and vocals button: while they play, while any is muted,
    /// and while their failure shows.
    var stemsOpen: Bool { stemsEngaged || stemsFailed || stemsAdjusted }

    func shown(_ key: DetectedKey) -> DetectedKey { relative ? key.relative : key }
    /// The key that is heard, as the HUD names it.
    var heard: DetectedKey? { key.map { shown($0.transposed(by: shift)) } }
    /// Holds off the automatic dismissal of a result while the pointer is over the HUD, and turns on the keys
    /// that pick a key by its letter.
    var hovering = false {
        didSet { if hovering != oldValue { onHoverChange() } }
    }
    var onHoverChange: () -> Void = {}

    /// A key picked in the rows or on the rings: its shift, and whether it is in the other mode than the song.
    var onShift: (Int, Bool) -> Void = { _, _ in }
    var onClose: () -> Void = {}
    var onStop: () -> Void = {}
    var onKeep: () -> Void = {}
    var onKeepTempo: () -> Void = {}
    var onKeepInstruments: () -> Void = {}
    var onLayout: () -> Void = {}
    var onSave: () -> Void = {}
    var onSaveCancel: () -> Void = {}
    var onSaveStop: () -> Void = {}
    var onLyrics: () -> Void = {}
    var onKaraoke: () -> Void = {}
    /// Slower with -1, faster with 1, and the song's own tempo with 0.
    var onSpeed: (Int) -> Void = { _ in }
    var onLyricsRetry: () -> Void = {}
    var onLyricsEdit: () -> Void = {}
    /// A stem chip or its key: mute it or play it again, or with Option play only that stem.
    var onStem: (Stem, Bool) -> Void = { _, _ in }
    /// The V key and karaoke's Vocals pill: the vocals muted, or playing again.
    var onVocals: () -> Void = {}
    var onStemsReset: () -> Void = {}
    /// The Separate instruments and vocals button.
    var onSeparate: () -> Void = {}
    /// The ✕ on the stems: every stem plays again, and the Separate button takes their place.
    var onStemsClose: () -> Void = {}
    var onStemsRetry: () -> Void = {}
    var onSlowRetry: () -> Void = {}
    /// Files or links dropped on the HUD, which Muskey plays.
    var onOpen: ([URL]) -> Void = { _ in }
    /// A click on the record: play or pause.
    var onPlayPause: () -> Void = {}
    /// The previous (-1) or next (1) song, from the buttons beside the record.
    var onSkip: (Int) -> Void = { _ in }
    /// What was said about the song that plays in a preset. Nil while no preset plays.
    @Published var blendVerdict: BlendVerdict?
    /// Like and Dislike show, so their keys work. Karaoke, the card's lyrics and the back of the record hide them.
    var verdictShown: Bool { blendVerdict != nil && !lyricsFocus && !(card && lyricsShown) && !queueShown && !recentsFlipped && !albumShown && tagsDraft == nil }
    /// A link in the HUD, like the credit under the lyrics, opens in the browser.
    var onLink: (URL) -> Void = { _ in }
    /// A file or a link is dragged over the HUD.
    @Published var dropTargeted = false
    /// The zone under a drag of songs while the queue has songs: Play Now or Add to Queue.
    @Published var dropZone: DropZone?

    /// The queue of Muskey Player (Q), on the back of the record in the wide layout and on the back of the card.
    @Published var queue: [QueueItem] = []
    @Published var queueCurrent: UUID?
    @Published var queueShown = false
    /// The song plays in another app. The queue belongs to Muskey Player, so Q, the queue's menu items and the Add to
    /// Queue zone are left out, and songs added from the keys or a drop play now.
    @Published var otherPlayer = false
    @Published var queueSelection: Set<UUID> = []
    /// Where the list of the queue is, in the coordinates of the HUD's window from its top left. Scrolls and drags
    /// there stay in the list, instead of skipping songs and moving the panel.
    var queueFrame: CGRect?
    var onQueuePlay: (UUID) -> Void = { _ in }
    /// The songs that Muskey Player played last, on the back of the record while nothing plays.
    @Published var recents: [QueueItem] = []
    @Published var recentsShown = false
    /// The recent song that Return plays, which ↑ and ↓ move.
    @Published var recentsSelection: UUID?
    /// The record shows the recents: nothing plays and the queue doesn't show.
    var recentsFlipped: Bool { recentsShown && phase == .idle && !queueShown && !albumShown && tagsDraft == nil }
    /// The record shows the queue, the album, the recents or the tags of a download on its back.
    var backShown: Bool { queueShown || albumShown || recentsFlipped || tagsDraft != nil }
    /// The tags of a link download that waits for Keep, on the back of the record once it downloaded.
    @Published var tagsDraft: TagsDraft?
    /// Tab over the HUD starts typing in the Title of the tags, on each change.
    @Published var tagsFocusRequest = 0
    @Published var tagsKeepRequest = 0
    var onTagsTyping: (Bool) -> Void = { _ in }
    var onTagsKeep: ([TagField: String]) -> Void = { _ in }
    var onTagsClose: () -> Void = {}
    /// Link downloads that wait for Keep, for the gentle reminder beside the ✕.
    @Published var waitingDownloads = 0
    var onDownloads: () -> Void = {}
    /// The album of a song that Muskey Player plays alone, which a swipe up on the record shows in place of a queue
    /// of one song.
    @Published var album: SongAlbum?
    @Published var albumShown = false
    /// What the back of the record shows, kept while the record turns back to its front.
    @Published var backSide = RecordBackSide.queue
    /// The song of the album that Return plays, which ↑ and ↓ move.
    @Published var albumSelection: UUID?
    /// Plays the album from its song at this index.
    var onAlbumPlay: (Int) -> Void = { _ in }
    var onAlbumClose: () -> Void = {}
    /// How the record turns over to its back, which a swipe holds part of the way.
    let turn = RecordTurn()
    /// Where the side that turns over is, and the record of the card, in the coordinates of the HUD's window from its
    /// top left. A swipe up and down that starts there turns the record.
    var flipFrame: CGRect?
    var discFrame: CGRect?
    /// The back of the record, which reaches past the side that turns in the wide layout.
    var backFrame: CGRect?
    /// A swipe holds the record turned, with its back to the front past half the turn, nil without a swipe.
    @Published var heldBack: Bool?
    /// The queue or the album shows on the back of the record, or the back faces the front under a swipe.
    var listBack: Bool { heldBack ?? (queueShown || albumShown || tagsDraft != nil) }
    /// The pointer rests on the record, whose gestures the hints show in place of the keys.
    @Published var recordHintsShown = false
    /// The pointer is over the card's record, and not over the song's title under it.
    @Published var overDisc = false
    /// What a swipe up on the record shows: the queue of Muskey Player, or the album of a song that plays alone.
    var swipeSide: RecordBackSide? {
        guard !otherPlayer, !queue.isEmpty else { return nil }
        if queue.count == 1, let album, queue.first?.file == album.file { return .album }
        return .queue
    }
    var recordHints: RecordHints? {
        recordHintsShown ? RecordHints(back: swipeSide?.rawValue, seek: seekable, restart: restartable) : nil
    }
    var onRecentPlay: (QueueItem) -> Void = { _ in }
    var onRecentAdd: (QueueItem) -> Void = { _ in }
    var onRecentRemove: (QueueItem) -> Void = { _ in }
    var onRecentsClear: () -> Void = {}
    /// Edit Tags… on a song of Recents.
    var onRecentEditTags: (QueueItem) -> Void = { _ in }
    /// Edit Tags… on a song of the album on the back of the record, or Edit Album Tags… with nil.
    var onAlbumEditTags: (Int?) -> Void = { _ in }
    /// The version that a scheduled check found, which the gentle reminder beside the close button offers.
    @Published var newVersion: String?
    var onUpdate: () -> Void = {}
    /// The HUD shows the sources without a listen, from the hotkey: Live system sound takes the place of Nothing
    /// playing, and starts the listen.
    @Published var sources = false
    /// The hotkey's symbols, on Live system sound.
    @Published var hotkeySymbols = ""
    var onListen: () -> Void = {}
    var onQueueRemove: (Set<UUID>) -> Void = { _ in }
    var onQueueMove: (Set<UUID>, Int) -> Void = { _, _ in }
    var onQueuePlayNext: (UUID) -> Void = { _ in }
    var onQueueToggle: () -> Void = {}
    /// Songs dropped on Add to Queue, after the song that plays with `next`.
    var onAdd: ([URL], Bool) -> Void = { _, _ in }
    /// The ⋯ button in the corner.
    var onMore: () -> Void = {}

    /// The waveform of the song, with its zoom, its lanes and the region loop, in their own object so that the
    /// waveform redraws without the rest of the HUD.
    let wave = WaveState()
    /// Settings > HUD > Waveform, and W over the HUD.
    @Published var waveformShown = Preferences.shared.waveform
    @Published var waveformStyle = Preferences.shared.waveformStyle
    /// The region loop (R), on the waveform, the time bar and the lyrics.
    @Published var loop: LoopRegion?
    /// The chords of a song in Muskey Player, in its own key, over the lyrics. Empty while they aren't known, and while
    /// the Chords pill hides them.
    @Published var chords: [ChordMark] = []
    /// The song in Muskey Player has chords, shown or hidden, so the lyrics show the Chords pill and the capo.
    @Published var chordsFound = false
    /// The Chords pill: shows or hides the chords over the lyrics.
    var onChords: () -> Void = {}
    /// The capo's − and + beside the Chords pill: the fret that the capo moves to.
    var onCapo: (Int) -> Void = { _ in }
    /// ⌥← and ⌥→ over the chords: the fret of a capo, which moves the chords shown down by as many semitones and leaves
    /// the song as it is.
    @Published var capo = 0
    var onLoopSet: (LoopEnd, Double) -> Void = { _, _ in }
    var onLoopTyping: (Bool) -> Void = { _ in }
    /// T over the HUD: the stems that can be transcribed into notes, in place of the key column.
    @Published var notesPicking: NotesPicking?
    var onNotesSelect: (Stem) -> Void = { _ in }
    var onNotesStart: () -> Void = {}
    var onNotesStartFull: () -> Void = {}
    /// The whole song (true) or the region loop (false), in T's picker while a region loop is set.
    var onNotesPart: (Bool) -> Void = { _ in }
}

/// The waveform of the song that plays: whole for a file, and drawn while it plays for a song from another player.
final class WaveState: ObservableObject {
    @Published var waveform: SongWaveform?
    /// 1 shows the whole song, and more shows a close-up of the moments around the playhead (⌘+ and ⌘−, a pinch, ⌘
    /// with a scroll).
    @Published var zoom = 1.0
    /// ⌥W: one lane per picked stem, while the stems of the whole song are known.
    @Published var lanes = false
    /// The share of the song separated while ⌥W waits for the stems of the whole song, nil when it doesn't wait.
    @Published var lanesSeparating: Double?
    /// The stems that get a lane, picked with the chips under the lanes and kept for the next songs.
    @Published var laneStems = Preferences.shared.waveformLanes
    /// The pointer is over the waveform, and its keys take the place of the hints row, or of the song's lines on the card.
    @Published var hovered = false
    /// The end of the region loop whose tab is under the pointer, which ← and → nudge. An end that a nudge moved out
    /// from under a pointer that stayed still stays the one that they nudge until the pointer moves, so that the
    /// arrows don't start moving the song instead.
    @Published var loopEnd: LoopEnd?
    /// The end whose tab is under the pointer, as the tab's hover says.
    private var pointerEnd: LoopEnd?
    /// Where the pointer was when an end of the loop last moved.
    var endMovedUnder: NSPoint?

    static let zoomLimit = 40.0

    /// The tab of an end got the pointer or lost it. A tab that moved away from a pointer that stayed where it was when
    /// the end moved keeps its end.
    func hoverEnd(_ end: LoopEnd?) {
        pointerEnd = end
        if end == nil, loopEnd != nil, endMovedUnder == NSEvent.mouseLocation { return }
        if loopEnd != end { loopEnd = end }
    }

    /// The pointer moved, so an end kept after a nudge gives way to the one under the pointer.
    func pointerMoved() {
        if loopEnd != pointerEnd { loopEnd = pointerEnd }
    }

    func clearEnd() {
        pointerEnd = nil
        endMovedUnder = nil
        if loopEnd != nil { loopEnd = nil }
    }

    func toggleLane(_ stem: Stem) {
        if laneStems.contains(stem) { laneStems.remove(stem) } else { laneStems.insert(stem) }
        Preferences.shared.waveformLanes = laneStems
    }

    func zoom(by factor: Double) {
        let next = min(Self.zoomLimit, max(1, zoom * factor))
        // Close to 1 means the whole song, so the last step out lands on it exactly. Only a step out snaps: a pinch
        // and a ⌘ scroll zoom in by 1–3% an event, which snapped back to the whole song on every event.
        zoom = factor < 1 && next < 1.08 ? 1 : next
    }
}

/// The level of each stem, in the order of `Stem`, 20 times a second while the stems play and the HUD shows.
/// A flag that the main thread sets and another thread reads, such as Stop Here for a transcription that runs.
final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

final class StemMeters: ObservableObject {
    @Published var levels = [Float](repeating: 0, count: Stem.allCases.count)
}

/// What a scroll over the HUD adjusts: the tempo of a song in Muskey Player, the volume of a stem, or the place in
/// the song, over the time bar.
enum ScrollRegion: Hashable {
    case tempo
    case stem(Stem)
    case timeBar
    /// The waveform, where a scroll moves the song as over the time bar, and ⌘ with a scroll zooms.
    case waveform
    /// An instrument of the preset that is edited.
    case instrument(SongTrait)

    /// A scroll here moves the song, sideways as well as up and down.
    var seeks: Bool { self == .timeBar || self == .waveform }
}

/// The scroll that adjusts the tempo or a stem, in its own object so that the lift redraws only what it moves.
final class ScrollFeel: ObservableObject {
    /// What the scroll that goes on adjusts.
    @Published var region: ScrollRegion?
    /// How far the fingers moved since the scroll began, from −1 down to 1 up, which lifts what they adjust.
    @Published var lift: CGFloat = 0
    /// Where each adjustable thing is in the HUD, in the coordinates of the HUD's window from its top left, by the
    /// view that shows it. The stems that fade out under the lyrics and the ones that fade in under the keys are both
    /// there for a moment, and each takes only its own place away.
    private(set) var frames: [UUID: (region: ScrollRegion, frame: CGRect)] = [:]

    func place(_ region: ScrollRegion, at frame: CGRect, by owner: UUID) { frames[owner] = (region, frame) }
    func remove(by owner: UUID) { frames[owner] = nil }
}

struct HUDView: View {
    @ObservedObject var model: HUDModel
    var tint = Tint.current
    @Environment(\.colorScheme) private var colorScheme
    /// Hides the key row or the instruments of karaoke a moment after the pointer leaves them.
    @State private var keysCollapse: Task<Void, Never>?
    @State private var stemsCollapse: Task<Void, Never>?

    /// The symbol of Record, in the red of the recording's orb, to stand out from the other buttons in its corner.
    private var recordRed: Color { colorScheme == .dark ? Color(red: 1, green: 0.3, blue: 0.27) : Color(red: 0.88, green: 0.16, blue: 0.14) }

    /// The key strip shows with the first estimate and stays on the result. Using it pins the HUD open.
    private var showsStrip: Bool { model.key != nil && (model.picking || model.phase == .done || model.phase == .listening) }

    /// How much taller the card gets when the stems take the place of the Separate instruments and vocals button.
    private static let cardStemsGrowth: CGFloat = 79.5
    /// The wide glass with the key row and the Separate instruments and vocals button, whose top edge stays where it was
    /// while the glass was centred in the panel.
    static let wideUsualHeight: CGFloat = 322

    private var cardStemsOpen: Bool { model.card && model.saving == nil && (model.opening == nil || model.openingGlass != nil) && !focus && !library && showsStrip && model.stemsAvailable && model.stemsOpen && !model.shortcuts }

    /// The ✕ closes the HUD while it stays up: with the key row, a listen, its result, or nothing playing. A failed
    /// listen closes by itself.
    /// A recording has no ✕: it never runs on without its HUD, and Stop and Cancel end it.
    private var closable: Bool { model.mic == nil && (library || model.picking || model.opening != nil || [.listening, .done, .idle].contains(model.phase)) }
    private var showsSave: Bool { model.mic == nil && showsStrip && model.saving == nil && model.opening == nil && !model.shortcuts && !focus && !library && model.savable && !(model.card && model.listBack) }

    /// Albums takes the glass, over everything but a recording and a save.
    private var library: Bool { model.libraryShown && model.mic == nil && model.saving == nil }

    /// The wide layout in the library, where the glass is as wide as the vinyl cabinet above it. The layout takes that
    /// whole width: the record keeps its place at the right edge, and the key column and its rows take the rest.
    private var dockedWide: Bool {
        model.docked && !model.card && model.mic == nil && model.saving == nil && !library && model.opening == nil && !model.shortcuts && !focus
    }

    /// In the library, the ✕ stays in the corner of the glass when a song opens, a save runs or the shortcuts show,
    /// which keep their own size in the middle of the glass. The card and karaoke keep their buttons on their own glass.
    private var dockedGlass: Bool { model.docked && !model.card && !focus }

    /// The radius of the glass's corners, the same in the library as over other apps.
    private var glassCorner: CGFloat { 26 }

    /// The key column of the wide layout in the library: the glass less its side paddings, the divider with its padding
    /// and the record with its padding. Without a record the key row keeps this width, so it doesn't change size when a
    /// record comes or goes.
    private static var dockedColumnWidth: CGFloat { AlbumsGlass.width - 2 * 30 - (30 + 1) - (30 + TurntableDeck.width) }

    /// The width of the key row, nil for the width of its keys.
    private var keyPickerWidth: CGFloat? { dockedWide ? Self.dockedColumnWidth : nil }

    /// The width that the stems under the key row match, and that the waveform and the recording's strip match with a
    /// margin. In the library they are wider by as much as the key row.
    private var rowWidth: CGFloat { dockedWide ? Self.dockedColumnWidth - (KeyPicker.naturalWidth - Self.keyRowWidth) : Self.keyRowWidth }

    /// The lyrics of the wide layout are as wide as the key row.
    private var lyricsWidth: CGFloat { dockedWide ? Self.dockedColumnWidth : 470 }

    /// The gentle reminder of an update, on the HUDs that have room at the top left: a song's key and the sources.
    private var updateShown: String? {
        guard let version = model.newVersion, !focus, !library, model.mic == nil, model.saving == nil, model.opening == nil, !model.shortcuts,
              showsStrip || model.phase == .idle,
              // The back of the card has its title in this row.
              !(model.card && model.backShown)
        else { return nil }
        return version
    }

    /// The gentle reminder of link downloads that wait for Keep, where the update's reminder goes.
    private var downloadsShown: Int? {
        guard model.waitingDownloads > 0, updateShown == nil, !focus, !library, model.mic == nil, model.saving == nil, model.opening == nil,
              !model.shortcuts, showsStrip || model.phase == .idle, !(model.card && model.backShown), model.tagsDraft == nil
        else { return nil }
        return model.waitingDownloads
    }

    /// The large lyrics take the place of either layout.
    private var focus: Bool { model.saving == nil && model.opening == nil && !model.shortcuts && !library && model.lyricsFocus && model.lyricsShown && showsStrip }

    /// The record shows while a song with a title plays, from the start of a listen.
    private var deckTrack: NowPlaying.Track? {
        // Nothing plays: an empty record, which plays whatever macOS played last.
        if model.phase == .idle { return NowPlaying.Track() }
        guard model.phase == .listening || model.phase == .done, let track = model.track, track.title?.isEmpty == false else { return nil }
        return track
    }

    /// The record of the song that plays while another one opens.
    private var openingDeck: OpeningDeck? {
        guard model.openingOverSong, let track = model.track, track.title?.isEmpty == false else { return nil }
        return OpeningDeck(track: track, artwork: model.artwork, playing: model.playing, spinning: model.shown && model.playing, flash: model.playFlash,
                           glass: model.openingGlass, relativeKeys: model.relativeKeys)
    }

    /// The timing of karaoke's lyrics while they don't come with times, for the status in its top row. The key row
    /// covers the top row while it shows.
    private var karaokeTiming: Lyrics.Timing? {
        guard focus, !model.karaokeKeys, case let .found(lyrics) = model.lyrics, lyrics.timing == .estimated || lyrics.timing == .written else { return nil }
        return lyrics.timing
    }

    var body: some View {
        let palette = Palette.of(colorScheme)
        Group {
            if let mic = model.mic {
                // A recording from the microphone takes the whole HUD until it stops.
                MicCard(mic: mic, meter: model.micMeter, palette: palette, keysActive: model.keysActive, stop: model.onMicStop, cancel: model.onMicCancel,
                        pause: model.onMicPause, edit: model.onMicEdit)
                    .transition(.opacity)
            } else if let saving = model.saving {
                // A save takes the whole HUD until it ends, in a compact layout with the record, so nothing else
                // changes while the song is saved.
                SavingCard(saving: saving, track: model.track?.title?.isEmpty == false ? model.track : nil, artwork: model.artwork,
                           spinning: model.shown && (saving.left == nil || model.playing), palette: palette,
                           cancel: model.onSaveCancel, stop: model.onSaveStop)
                    .transition(.opacity)
            } else if library {
                // Albums takes the place of either layout, in a glass that grows to its size, until Escape or its ✕
                // closes it or an album plays.
                AlbumCabinetView(model: model.library, recentsCount: model.recents.count, clearRecents: model.onRecentsClear) {
                    // The rows of the back of the record, under the title row of Albums, which clears them.
                    RecentsView(songs: model.recents, selection: model.recentsSelection, palette: palette, play: model.onLibraryRecentPlay,
                                add: model.onRecentAdd, remove: model.onRecentRemove, clear: model.onRecentsClear, close: model.onLibraryClose,
                                showsHeader: false, editTags: model.onRecentEditTags)
                }
                .transition(.opacity)
            } else if let opening = model.opening {
                // A song that opens takes the HUD until it plays, in the shape of the layout that it plays in.
                OpeningView(opening: opening, card: model.card, palette: palette, deck: openingDeck, cancel: model.onOpenCancel,
                            background: model.onOpenBackground, retry: model.onOpenRetry, install: model.onOpenInstall, dismiss: model.onOpenCancel)
                    .transition(.opacity)
            } else if model.shortcuts {
                // Every key and gesture, in place of the layout that they work on, until ?, Escape or the ✕ closes
                // them. A key opens them, so they show at once.
                ShortcutsSheet(card: model.card, otherMode: model.key.map { $0.minor != model.relative ? "major" : "minor" } ?? "major",
                               hotkey: Preferences.shared.hotkey?.symbols ?? "", sourcesFirst: Preferences.shared.hotkeyAction == .sources,
                               linkHotkey: Preferences.shared.linkHotkey?.symbols ?? "", cabinetHotkey: Preferences.shared.cabinetHotkey?.symbols ?? "",
                               jumpHotkey: Preferences.shared.jumpHotkey?.symbols ?? "", maxHeight: model.card ? nil : wideMaxHeight, palette: palette) { model.shortcuts = false }
            } else if focus {
                lyricsFocus(palette)
            } else if model.card, let picking = model.notesPicking {
                // T shows the stems to transcribe in place of the card.
                NotesStemPicker(picking: picking, palette: palette, select: model.onNotesSelect, start: model.onNotesStart, startFull: model.onNotesStartFull,
                                pickPart: model.onNotesPart)
                    .padding(.horizontal, 22)
                    .padding(.top, 44)
                    .padding(.bottom, 18)
            } else if model.card {
                // Q turns the card over to the queue, and Nothing playing turns it over to the recents.
                RecordFlip(turn: model.turn, flipped: model.backShown, frame: { model.flipFrame = $0 }) {
                    HUDCard(model: model, palette: palette, showsKeys: showsStrip, track: deckTrack)
                } back: {
                    back(palette)
                        .padding(.top, 12)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 14)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.backFrame = $0 }
                }
            } else {
                wide(palette)
            }
        }
        // Sized to its content: the main column fills only the width that the hint bar adds.
        // A glass held at its size gives the layout its whole width, which keeps the record at the same place.
        // Albums has a size of its own, whatever the glass was held at.
        // In the library, the wide layout takes the whole width of the glass, so that its ✕, its buttons and the record
        // keep the same distance from the edges of the glass as on the screen.
        .fixedSize(horizontal: (model.heldGlass == nil && !dockedWide) || library, vertical: true)
        .frame(width: library ? nil : dockedGlass ? AlbumsGlass.width : model.heldGlass?.width)
        .frame(minWidth: 180, minHeight: max(92, library ? 0 : model.heldGlass?.height ?? 0), alignment: .top)
        .overlay(alignment: .topLeading) {
            // In karaoke, the close button, the timing of the lyrics, the key, the lyrics' source and the karaoke button
            // sit in one row.
            if closable || karaokeTiming != nil || showsSave || updateShown != nil || downloadsShown != nil {
                HStack(spacing: 10) {
                    if closable {
                        // Over the shortcuts, the ✕ closes them and leaves the HUD open, as Escape does.
                        // A song that opens covers the shortcuts, so there the ✕ closes the HUD.
                        // Over Albums, Escape closes Albums, and this ✕ closes the HUD.
                        CloseButton(size: focus ? 16 : 14, help: library ? "Close" : "Close (Esc)",
                                    action: { if model.shortcuts, model.opening == nil, !library { model.shortcuts = false } else { model.onClose() } })
                            .transition(.opacity)
                    }
                    // Beside the ✕ rather than in the row at the top right, where the card's record reached under it.
                    if showsSave {
                        RoundButton(symbol: "square.and.arrow.down", help: "Save the song with its changes (⌘S)", label: "Save", key: "⌘S",
                                    labelAfter: true, palette: palette, action: model.onSave)
                            .transition(.opacity)
                    }
                    if let version = updateShown {
                        // The card's circle of keys reaches up to this row, so there the pill stays a button until hovered.
                        if model.card {
                            RoundButton(symbol: "sparkles", help: "Show the update to v\(version)", label: "Update to v\(version)", labelAfter: true,
                                        tint: palette.accent, palette: palette, action: model.onUpdate)
                                .transition(.opacity)
                        } else {
                            UpdatePill(version: version, palette: palette, action: model.onUpdate)
                                .transition(.opacity)
                        }
                    }
                    if let count = downloadsShown {
                        DownloadsPill(count: count, compact: model.card, palette: palette, action: model.onDownloads)
                            .transition(.opacity)
                    }
                    if let timing = karaokeTiming {
                        LyricsTimingStatus(timing: timing, downloading: model.lyricsDownloading, writing: model.lyricsWriting && !model.lyricsSkipped,
                                           palette: palette, large: true)
                            .padding(.leading, model.picking ? 0 : 3)
                            .transition(.opacity)
                    }
                }
                .frame(height: focus ? 16 : 14)
                .padding(focus ? 15 : 12)
                .modifier(FocusDim(on: focus))
            }
        }
        .overlay(alignment: .topTrailing) {
            // The queue and the album have their own button in this corner, and the other buttons wait until they turn back.
            if showsStrip, model.mic == nil, model.saving == nil, model.opening == nil, !model.shortcuts, !model.listBack, !library {
                HStack(spacing: 6) {
                    // Karaoke keeps only its own button, which closes it.
                    if !focus {
                        RoundButton(symbol: "quote.bubble", help: model.lyricsShown ? "Close the lyrics (L)" : "Show the lyrics (L)", label: "Lyrics", key: "L",
                                    isOn: model.lyricsShown, palette: palette, action: model.onLyrics)
                            .transition(.opacity)
                    }
                    // Karaoke's lyrics name their source before its button, within reach of the pointer, and the Fix timing
                    // pill before it. The chords group sits at the top right of the lines.
                    if focus, !model.karaokeKeys, case let .found(lyrics) = model.lyrics {
                        LyricsBadges(lyrics: lyrics, palette: palette, large: true, showsStatus: false, showsChords: false)
                            .padding(.trailing, 4)
                            .transition(.opacity)
                    }
                    // Starts a recording from the microphone, and shows that Muskey can record at all.
                    if !focus {
                        RoundButton(symbol: "record.circle", help: "Record from the microphone" + (model.micHotkey.isEmpty ? "" : " (\(model.micHotkey))"),
                                    label: "Record", key: model.micHotkey.isEmpty ? nil : model.micHotkey,
                                    tint: recordRed, palette: palette, action: model.onMic)
                            .transition(.opacity)
                    }
                    // Karaoke has a button too, besides Return and ⌘K, so that it can be found and clicked like the lyrics.
                    // Return opens it while the lyrics show, and ⌘K from the keys.
                    RoundButton(symbol: "music.microphone", help: focus ? "Close karaoke (↩)" : model.lyricsShown ? "Open karaoke (↩)" : "Open karaoke (⌘K)",
                                label: "Karaoke", key: model.lyricsShown ? "↩" : "⌘K", isOn: focus, size: focus ? 26 : 20, palette: palette,
                                action: model.onKaraoke)
                    // Albums, to pick what plays next from the music folders. The card has no width for it once the
                    // buttons show their names, so there it stays in the ⋯ menu, with ⌘L.
                    if !focus, !model.card, !model.docked {
                        RoundButton(symbol: "square.stack", help: "Open the library (⌘L)", label: "Library", key: "⌘L",
                                    palette: palette, action: model.onAlbums)
                            .transition(.opacity)
                    }
                    // The layout is in the ⋯ menu, with S.
                    if !focus {
                        RoundButton(symbol: "ellipsis", help: model.otherPlayer ? "Waveform, layout and more" : "Queue, waveform and more", palette: palette,
                                    action: model.onMore)
                            .transition(.opacity)
                    }
                }
                .padding(focus ? 10 : 9)
                .modifier(FocusDim(on: focus))
                .transition(.opacity)
            }
        }
        // Songs dragged over the HUD blur it, and the zones where they can go show over it.
        .blur(radius: model.dropTargeted ? 8 : 0)
        // In light mode the dark record would show through the pale zones and under their text, so the HUD fades too.
        .opacity(model.dropTargeted && colorScheme == .light ? 0.45 : 1)
        .overlay {
            if model.dropTargeted {
                // While the queue has songs, a drag shows where the songs can go. With no queue to add to (an empty
                // one, or a song from another app), Play Now covers the whole HUD.
                DropZones(zone: model.dropZone, palette: Palette.of(colorScheme))
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: model.dropTargeted)
        .animation(.smooth(duration: 0.3), value: model.saving == nil)
        // Opened by a key or a drop, so the step shows almost at once, and its changes don't animate the layout.
        .animation(.easeOut(duration: 0.12), value: model.opening == nil)
        // In the library, the glass is as wide as the vinyl cabinet above it.
        .frame(width: model.docked ? AlbumsGlass.width : nil)
        .modifier(HUDBackground(tint: tint, scheme: colorScheme, corner: glassCorner))
        .modifier(SongDropTarget(model: model))
        .environment(\.recordRewinds, model.rewinds)
        .environment(\.songArriving, model.songArriving)
        .environment(\.recordActions, RecordActions(playPause: { model.onPlayPause() }, skip: { model.onSkip($0) }, scroll: model.scroll, scrub: model.scrub,
                                                    seek: { model.onSeekFraction($0) }, seekable: model.seekable, seekOff: model.seekOff,
                                                    seekWait: model.seekWait, restart: { model.onRestart() }, restartable: model.restartable))
        .environment(\.recordPlaying, model.playing)
        .environment(\.blendVerdict, model.blendVerdict)
        .environment(\.recordingWave, model.recording.map { RecordingWave(analysis: $0, heard: model.recordingHeard, edit: model.onRecordingEdit) })
        .environment(\.songLoop, model.loop)
        .environment(\.songChords, model.chords.isEmpty ? nil : SongChords(marks: model.chords, shift: model.shift, capo: model.capo))
        .environment(\.chordsControls, model.chordsFound ? ChordsControls(shown: !model.chords.isEmpty, capo: model.capo, shift: model.shift,
                                                                          toggle: { model.onChords() }, setCapo: { model.onCapo($0) }) : nil)
        .environment(\.lyricsTiming, model.timingPill)
        .environment(\.openURL, OpenURLAction { url in
            model.onLink(url)
            return .systemAction
        })
        .animation(.smooth(duration: 0.35), value: model.songArriving == nil)
        // A drag anywhere on the glass moves the panel (HUDPanel.sendEvent).
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.glassFrame = $0 }
        .onHover { model.hovering = $0 }
        .animation(.snappy, value: model.phase)
        .animation(.snappy, value: model.picking)
        .animation(.snappy(duration: 0.25), value: model.shift)
        .animation(.snappy(duration: 0.25), value: model.relative)
        .animation(.snappy(duration: 0.2), value: model.keepKey)
        .animation(.snappy(duration: 0.2), value: model.keepTempo)
        .animation(.snappy(duration: 0.2), value: model.keepInstruments)
        .animation(.smooth(duration: 0.4), value: model.key)
        .animation(.smooth(duration: 0.4), value: deckTrack?.song)
        .animation(.snappy(duration: 0.3), value: model.moved)
        .animation(.snappy(duration: 0.3), value: model.pending)
        .animation(.smooth(duration: 0.35), value: model.card)
        .animation(.snappy(duration: 0.3), value: model.relativeKeys)
        .animation(.snappy(duration: 0.3), value: model.lyricsShown)
        .animation(.snappy(duration: 0.3), value: model.stemsAvailable)
        .animation(.snappy(duration: 0.3), value: model.stemsOpen)
        // Karaoke is opened by a key or a click, so it shows almost at once instead of growing into place.
        .animation(.easeOut(duration: 0.12), value: model.lyricsFocus)
        .animation(.easeOut(duration: 0.15), value: model.keysActive)
        // The card is taller than the wide glass, so it grows up from where the bottom of the wide glass sits,
        // instead of reaching down toward the Dock. The stems open downward, which keeps the top of the card and its
        // corner buttons in place and the card inside the panel.
        .padding(.bottom, model.card && !focus ? HUDPanel.size.height / 2 - 150 - (cardStemsOpen ? Self.cardStemsGrowth : 0) : 0)
        // The wide glass keeps its top edge where a glass of its usual height has it, and grows down, so that the stems,
        // their button and the hints that come and go under the key row leave the title, the keys and the record in
        // place. Centred, every change of height moved the whole glass by half of it.
        .padding(.top, !model.card && !focus ? HUDPanel.size.height / 2 - Self.wideUsualHeight / 2 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: focus ? .center : model.card ? .bottom : .top)
    }

    /// The key beside the record, with the hint bar along the bottom, which has the lock and Stop Pitch Change at
    /// its right end.
    private func wide(_ palette: Palette) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                // Takes any width that the hint bar adds, so the record keeps the same gap on both sides: the side
                // padding of the glass on its right, and the same from the divider on its left.
                Group {
                    if let picking = model.notesPicking {
                        // T shows the stems to transcribe in place of the key column.
                        NotesStemPicker(picking: picking, palette: palette, select: model.onNotesSelect, start: model.onNotesStart, startFull: model.onNotesStartFull,
                                pickPart: model.onNotesPart, width: dockedWide ? Self.dockedColumnWidth : NotesStemPicker.width)
                            .frame(maxHeight: .infinity)
                    } else if model.lyricsShown, showsStrip {
                        // The stems stay under the lyrics, which get shorter by as much, so the vocals can be muted
                        // while the lyrics show.
                        VStack(spacing: 10) {
                            LyricsPanel(state: model.lyrics, line: model.lyricLine, palette: palette, width: lyricsWidth, height: lyricsHeight,
                                        downloading: model.lyricsDownloading, writing: model.lyricsWriting && !model.lyricsSkipped, waiting: model.lyricsWaiting, retry: model.onLyricsRetry,
                                        add: model.onLyricsEdit, edit: model.onLyricsEdit, showsFooter: false)
                            stems(palette)
                        }
                        .transition(.opacity)
                    } else {
                        main(palette)
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity)
                // The timing and the service of the lyrics, at the top right of this side, in the row of the close
                // button.
                .overlay(alignment: .topTrailing) {
                    if model.lyricsShown, showsStrip, case let .found(lyrics) = model.lyrics {
                        LyricsBadges(lyrics: lyrics, downloading: model.lyricsDownloading, writing: model.lyricsWriting && !model.lyricsSkipped, palette: palette)
                            .offset(y: -13)
                            .transition(.opacity)
                    }
                }
                if let track = deckTrack {
                    Rectangle()
                        .fill(palette.ink.opacity(0.1))
                        .frame(width: 1)
                        .padding(.leading, 30)
                        .transition(.opacity)
                    // Q turns this side over to the queue, which takes the margins around the record too.
                    RecordFlip(turn: model.turn, flipped: model.backShown, frame: { model.flipFrame = $0 }) {
                        TurntableDeck(track: track, artwork: model.artwork, playing: model.playing, spinning: model.shown && model.playing,
                                      flash: model.playFlash, palette: palette)
                            .onHover { model.overRecord = $0 && !model.backShown }
                    } back: {
                        back(palette)
                            .padding(.horizontal, -20)
                            .padding(.top, -8)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.backFrame = $0 }
                    }
                    .padding(.leading, 30)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .padding(.horizontal, 30)
            .padding(.top, 22)
            .padding(.bottom, showsStrip ? 16 : 22)

            if showsStrip, let key = model.key {
                // The ? button sits as close to the lock as Stop Pitch Change does.
                HStack(spacing: 6) {
                    // The stem picker of T has its own keys under it, and the keys of the key row don't work while it
                    // shows. The open lock is drawn over the hints, which fade out under it.
                    BandKeys(wave: model.wave, seek: model.seekable, loop: model.loop != nil, hintsOpacity: model.notesPicking == nil && !model.lockOpen ? model.hintsOpacity : 0,
                             pinsControls: model.lockOpen, record: model.recordHints, palette: palette) {
                        KeyHints(lyrics: model.lyricsShown, vocals: model.stemsAvailable, seek: model.seekable, restart: model.restartable, chords: !model.chords.isEmpty, otherMode: key.minor != model.relative ? "major" : "minor", palette: palette)
                    } controls: {
                        PitchControls(model: model, palette: palette, small: true)
                    }
                    .animation(.easeOut(duration: 0.12), value: model.lockOpen)
                    RoundButton(symbol: "questionmark", help: "Shortcuts (?)", isOn: model.shortcuts, size: HUDButton.questionSize, palette: palette) { model.shortcuts.toggle() }
                }
                .frame(maxWidth: .infinity)
                .padding(.leading, 20)
                .padding(.trailing, 10)
                .padding(.vertical, 7)
                .background(palette.ink.opacity(0.04))
                .overlay(alignment: .top) { Rectangle().fill(palette.ink.opacity(0.1)).frame(height: 1) }
                .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: glassCorner, bottomTrailingRadius: glassCorner))
                .transition(.opacity)
            }
        }
    }

    /// The back of the record: the recents while nothing plays, the album of a song opened alone after a swipe up,
    /// and the queue otherwise.
    @ViewBuilder private func back(_ palette: Palette) -> some View {
        if let draft = model.tagsDraft {
            TagsBack(draft: draft, palette: palette, compact: !model.card, focusRequest: model.tagsFocusRequest, keepRequest: model.tagsKeepRequest, typing: model.onTagsTyping,
                     keep: model.onTagsKeep, close: model.onTagsClose, headerInset: model.card ? 22 : 0)
                // The size of the record's side, with the fields from its top like the queue's rows.
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else if model.backSide == .album, !model.recentsFlipped, let album = model.album {
            AlbumView(album: album, current: model.queue.first { $0.id == model.queueCurrent }?.url, selection: model.albumSelection, palette: palette,
                      compact: !model.card, play: model.onAlbumPlay, close: model.onAlbumClose, frame: { model.queueFrame = $0 },
                      headerInset: model.card ? 22 : 0, editTags: model.onAlbumEditTags)
        } else if model.recentsFlipped {
            VStack(spacing: 12) {
                RecentsView(songs: model.recents, selection: model.recentsSelection, palette: palette, compact: !model.card, play: model.onRecentPlay, add: model.onRecentAdd,
                            remove: model.onRecentRemove, clear: model.onRecentsClear, close: { model.recentsShown = false }, frame: { model.queueFrame = $0 },
                            headerInset: model.card ? 22 : 0, editTags: model.onRecentEditTags)
                // The whole card turns over, so the buttons of Nothing playing come along under the recents.
                if model.card { IdleActions(model: model, palette: palette, liveSound: model.sources) }
            }
        } else {
            queue(palette)
        }
    }

    /// The queue, on the back of the record in the wide layout and on the back of the card.
    private func queue(_ palette: Palette) -> some View {
        QueueView(songs: model.queue, current: model.queueCurrent, selection: $model.queueSelection, palette: palette, compact: !model.card,
                  play: model.onQueuePlay, remove: model.onQueueRemove, move: model.onQueueMove, playNext: model.onQueuePlayNext,
                  close: model.onQueueToggle, frame: { model.queueFrame = $0 }, headerInset: model.card ? 22 : 0)
    }

    /// The title fills as the listen goes on, so there is no progress bar under it.
    private func main(_ palette: Palette) -> some View {
        VStack(spacing: 7) {
            VStack(spacing: 12) {
            TitleLine(model: model, palette: palette, optionHint: true)
            if model.phase == .idle {
                IdleActions(model: model, palette: palette, rowWidth: dockedWide ? Self.dockedColumnWidth : IdleActions.wideRowWidth)
                    .transition(.opacity)
            }
            if model.pending ?? model.heard != nil {
                ShiftPills(model: model, palette: palette)
                    .padding(.top, -6)
            }
            if showsStrip, let key = model.key {
                KeyPicker(original: key, shift: model.shift, relative: model.relative, showsRelatives: model.relativeKeys, flipped: model.flipped != model.relative,
                          accidentals: model.accidentals, palette: palette, width: keyPickerWidth, select: model.onShift)
                    // The row still has the last song's keys while a new song waits for its key.
                    .opacity(model.pending == nil ? 1 : 0.4)
                    .allowsHitTesting(model.pending == nil)
                    .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .top)))
            }
            if showsWaveform(.ribbon) {
                waveform(palette, width: rowWidth - 14, height: 40)
                    .transition(.opacity)
            }
            // A recording from the microphone: its parts along the waveform, and how readily each kind is heard.
            if let recording = model.recording, showsStrip {
                VStack(spacing: 8) {
                    RecordingStrip(analysis: recording, palette: palette, edit: model.onRecordingEdit)
                        .frame(width: rowWidth - 14, height: 16)
                    SensitivityRow(sensitivity: recording.sensitivity, palette: palette) { sensitivity in
                        var changed = recording
                        changed.sensitivity = sensitivity
                        model.onRecordingEdit(changed)
                    }
                    .frame(width: rowWidth - 14)
                }
                .padding(.top, -4)
                .transition(.opacity)
            }
            }
            // The key sits at the top of the space above the stems rather than in its middle, so that the stems, which
            // take more of that space than their button, leave the title and the keys where they are. Without the key row
            // nothing grows under the title, so Nothing playing, a failed listen and a listen with nothing under its title
            // yet sit in the middle.
            .frame(maxHeight: .infinity, alignment: !showsStrip && (model.pending ?? model.heard) == nil ? .center : .top)
            // The stems stay at the bottom of this column, beside the record, so they don't make the glass taller.
            stems(palette)
        }
        // The strip grows up from the hints bar across the whole column, behind the stems and their button.
        .background(alignment: .bottom) {
            if showsWaveform(.strip) {
                GeometryReader { column in
                    waveform(palette, width: column.size.width + 40, height: 30)
                        .frame(width: column.size.width + 40, height: 30)
                        .offset(x: -20, y: column.size.height - 30 + 16)
                }
                .transition(.opacity)
            }
        }
    }

    /// The waveform shows in `style` while a song with a length plays and the key row shows.
    private func showsWaveform(_ style: WaveformStyle) -> Bool {
        showsStrip && model.key != nil && model.waveformShown && model.waveformStyle == style && deckTrack?.duration != nil && model.phase != .idle
    }

    private func waveform(_ palette: Palette, width: CGFloat, height: CGFloat) -> some View {
        WaveformHost(wave: model.wave, track: deckTrack, style: model.waveformStyle, width: width, height: height, ticking: model.shown && model.playing,
                     bpm: model.shownTempo?.bpm, muted: model.stemsMuted, loop: model.loop, setLoop: model.onLoopSet, typing: model.onLoopTyping, palette: palette)
    }

    /// Karaoke: the lyrics large in a glass as tall as the screen allows, with the key at the top and the record
    /// rising from the bottom edge. The key turns into the key row while the pointer is over it, and the cover in the
    /// middle of the record shows the instruments and vocals. With no song playing there is no record, and the hints
    /// sit under the lyrics, dimmed until the pointer is over them.
    private func lyricsFocus(_ palette: Palette) -> some View {
        let track = deckTrack
        return VStack(spacing: 0) {
            // The key's place in the top row, which the overlay fills.
            Color.clear.frame(height: Self.focusRowHeight).padding(.top, Self.focusRowTop)
            GeometryReader { space in
                LyricsPanel(state: model.lyrics, line: model.lyricLine, palette: palette, width: Self.focusLyricsWidth, height: space.size.height, large: true,
                            downloading: model.lyricsDownloading, writing: model.lyricsWriting && !model.lyricsSkipped, waiting: model.lyricsWaiting,
                            rewind: model.karaokeCountdown, retry: model.onLyricsRetry, add: model.onLyricsEdit, edit: model.onLyricsEdit)
                    .overlay { if track == nil { PlayFlashView(flash: model.playFlash, size: 80) } }
            }
            .frame(width: Self.focusLyricsWidth)
            .padding(.top, 8)
            if let track {
                KaraokeRecord(track: track, artwork: model.artwork, spinning: model.shown && model.playing, flash: model.playFlash, side: recordSide,
                              width: Self.focusWidth, palette: palette, hoverLabel: { karaokeHover($0, \.karaokeStems, $stemsCollapse) }) {
                    karaokeFooter
                }
                .overlay(alignment: .bottom) { karaokeStems(palette) }
                .padding(.top, 6)
            } else {
                VStack(spacing: 8) {
                    if let track = deckTrack {
                        Text([track.title, track.artist].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · "))
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(palette.muted)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: Self.focusLyricsWidth)
                    }
                    // FocusDim makes these faint without the pointer, so they get no second dim.
                    KeyHints(lyrics: true, focus: true, vocals: model.stemsAvailable, seek: model.seekable, restart: model.restartable, karaokeKeys: model.karaokeKeys, chords: !model.chords.isEmpty, otherMode: otherMode,
                             palette: palette)
                }
                .modifier(FocusDim(on: true))
                // Without the record, the song and the hints show the instruments and vocals.
                .onHover { karaokeHover($0, \.karaokeStems, $stemsCollapse) }
                .overlay(alignment: .bottom) { karaokeStems(palette).padding(.bottom, 40) }
                .padding(.top, 10)
                .padding(.bottom, 12)
            }
        }
        .frame(width: Self.focusWidth, height: focusHeight)
        .overlay(alignment: .top) { karaokeKey(palette).padding(.top, Self.focusRowTop) }
        .overlay { if track != nil { karaokeTransport(palette) } }
    }

    /// Karaoke's playback buttons, in a pill of their own between the lyrics and the record, which doesn't hold them,
    /// since its cover shows the instruments and vocals.
    private func karaokeTransport(_ palette: Palette) -> some View {
        KaraokeTransport(size: 30, ink: palette.ink)
            .padding(.horizontal, 4)
            .background(Capsule().fill(palette.ink.opacity(0.07)))
            .overlay(Capsule().strokeBorder(palette.ink.opacity(0.1), lineWidth: 0.5))
            .modifier(FocusDim(on: true))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, KaraokeRecord<EmptyView>.height(side: recordSide) + 2)
    }

    /// The mode that Option picks keys in: the one that the key row hides.
    private var otherMode: String { model.key.map { $0.minor != model.relative ? "major" : "minor" } ?? "" }

    /// The hints along the bottom edge of the record, no wider than the record: the keys of the lyrics, or the keys
    /// that change the key while the key row shows.
    private var karaokeFooter: some View {
        KeyHints(style: .footer, lyrics: true, focus: true, vocals: model.stemsAvailable, seek: model.seekable, restart: model.restartable, karaokeKeys: model.karaokeKeys, chords: !model.chords.isEmpty, otherMode: otherMode,
                 palette: Palette.of(.dark))
            .padding(.horizontal, 12)
            .padding(.top, 4)
            .padding(.bottom, 5)
            .background {
                UnevenRoundedRectangle(topLeadingRadius: 10, topTrailingRadius: 10)
                    .fill(Color(white: 0.06).opacity(0.75))
                    .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.08)).frame(height: 1).padding(.horizontal, 8) }
            }
            .environment(\.colorScheme, .dark)
            .opacity(model.hintsOpacity)
    }

    /// The key in the top row, which turns into the key row while the pointer is over it.
    /// The key at the top of karaoke, which opens the key row while the pointer is over it. With the instruments
    /// model, the Vocals pill sits under the key, and the key row takes the pill's place while it is open. Only the
    /// key opens the row, never the pill.
    private func karaokeKey(_ palette: Palette) -> some View {
        let pill = model.stemsAvailable && showsStrip
        return VStack(spacing: 6) {
            ZStack(alignment: .top) {
                if model.karaokeKeys, !pill, let key = model.key {
                    karaokeKeyRow(key, palette)
                } else {
                    TitleLine(model: model, palette: palette, symbolSize: 13, keySize: 15, relativeSize: 11, listeningSize: 15)
                        .frame(height: Self.focusRowHeight)
                        .padding(.horizontal, 14)
                        .contentShape(Rectangle())
                        .opacity(0.75)
                        .transition(.opacity)
                }
            }
            .onHover { karaokeHover($0, \.karaokeKeys, $keysCollapse) }
            if pill {
                if model.karaokeKeys, let key = model.key {
                    karaokeKeyRow(key, palette)
                        .onHover { karaokeHover($0, \.karaokeKeys, $keysCollapse) }
                } else {
                    KaraokeVocalsPill(muted: model.stemsMuted.contains(.vocals), hudHovered: model.hovering, palette: palette, action: model.onVocals)
                        .transition(.opacity)
                }
            }
        }
    }

    private func karaokeKeyRow(_ key: DetectedKey, _ palette: Palette) -> some View {
        KeyPicker(original: key, shift: model.shift, relative: model.relative, showsRelatives: model.relativeKeys, flipped: model.flipped != model.relative,
                  accidentals: model.accidentals, palette: palette, select: model.onShift)
            // A new song still waits for its key.
            .opacity(model.pending == nil ? 1 : 0.4)
            .allowsHitTesting(model.pending == nil)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(KaraokePopup())
            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
    }

    /// The instruments and vocals over the record's cover while the pointer is over it, or the button that separates
    /// them. The number keys mute and solo them without the pointer there too.
    @ViewBuilder private func karaokeStems(_ palette: Palette) -> some View {
        if model.karaokeStems, showsStrip, model.stemsAvailable {
            Group {
                if model.stemsOpen {
                    StemsRow(model: model, palette: palette, compact: true)
                        .frame(width: Self.keyRowWidth)
                } else {
                    SeparateButton(palette: palette, action: model.onSeparate, refused: model.captureReminder == .stems,
                                   open: model.onCaptureSettings, dismiss: model.onCaptureDismiss)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(KaraokePopup())
            .padding(.bottom, 30)
            .onHover { karaokeHover($0, \.karaokeStems, $stemsCollapse) }
            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)))
        }
    }

    /// Shows a part of karaoke while the pointer is over its spot, and hides it a moment after the pointer leaves, so
    /// that the pointer can move from the spot onto what it shows.
    private func karaokeHover(_ inside: Bool, _ flag: ReferenceWritableKeyPath<HUDModel, Bool>, _ collapse: Binding<Task<Void, Never>?>) {
        collapse.wrappedValue?.cancel()
        if inside {
            guard !model[keyPath: flag] else { return }
            withAnimation(.snappy(duration: 0.2)) { model[keyPath: flag] = true }
        } else {
            collapse.wrappedValue = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                withAnimation(.snappy(duration: 0.2)) { model[keyPath: flag] = false }
            }
        }
    }

    /// The record fills the glass's width, short of the corners that hold the times, and leaves the lyrics at least
    /// 300 points on a short screen.
    private var recordSide: CGFloat { min(540, max(360, (focusHeight - 340) * 2)) }

    private static let focusRowTop: CGFloat = 10
    private static let focusRowHeight: CGFloat = 26
    private static var focusWidth: CGFloat { focusLyricsWidth + 56 }

    /// The large lyrics fill the screen's height, with a margin, up to a height that still reads as one glass.
    /// The tallest that the wide glass gets: from its top, which stays where a glass of the usual height has it, down
    /// to the bottom of the panel less the room of its shadow, and never taller than the screen.
    private var wideMaxHeight: CGFloat {
        min(HUDPanel.size.height / 2 + Self.wideUsualHeight / 2 - GlassShadow.margin, model.screenHeight - 2 * HUDPanel.screenMargin)
    }

    private var focusHeight: CGFloat { min(Self.focusMaxHeight, max(560, model.screenHeight - 2 * HUDPanel.screenMargin)) }
    static let focusMaxHeight: CGFloat = 1000
    private static let focusLyricsWidth: CGFloat = 600

    /// The Separate instruments and vocals button, or the stems in its place, under the keys or the lyrics.
    @ViewBuilder private func stems(_ palette: Palette) -> some View {
        if showsStrip, model.stemsAvailable {
            if model.stemsOpen {
                StemsRow(model: model, palette: palette, compact: true)
                    .frame(width: rowWidth)
                    .transition(.opacity)
            } else {
                SeparateButton(palette: palette, action: model.onSeparate, refused: model.captureReminder == .stems,
                               open: model.onCaptureSettings, dismiss: model.onCaptureDismiss)
                    // Quiet until the pointer is over it, so the keys read first.
                    .modifier(FocusDim(on: model.captureReminder != .stems))
                    .transition(.opacity)
            }
        }
    }

    /// The lyrics in the wide layout keep the glass at the same height with the stems or the button under them.
    private var lyricsHeight: CGFloat {
        guard model.stemsAvailable else { return 250 }
        // The stems are smaller while the pointer is away from the HUD, and the lyrics take the room that they leave.
        return model.stemsOpen ? 250 - (model.keysActive ? Self.stemsRowHeight : Self.compactStemsRowHeight) : 250 - Self.separateButtonHeight
    }

    private static let stemsRowHeight: CGFloat = 106
    private static let compactStemsRowHeight: CGFloat = 72
    private static let separateButtonHeight: CGFloat = 34

    /// The width of the key row, which the stems under it match.
    private static let keyRowWidth: CGFloat = 466
}

/// The glass of the key row and the instruments that karaoke shows over the lyrics and the record.
private struct KaraokePopup: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20)
        shape.fill(scheme == .dark ? Color(white: 0.13).opacity(0.96) : Color(red: 0.99, green: 0.97, blue: 0.95).opacity(0.97))
            .overlay(shape.strokeBorder(.white.opacity(scheme == .dark ? 0.08 : 0.6), lineWidth: 1))
            .shadow(color: .black.opacity(0.22), radius: 18, y: 8)
    }
}

/// Everything around the large lyrics fades back until the pointer is over it, and so do the busy buttons of the
/// layouts.
struct FocusDim: ViewModifier {
    let on: Bool
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .opacity(on && !hovering ? 0.3 : 1)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.15), value: hovering)
            .animation(.easeOut(duration: 0.25), value: on)
    }
}

/// How the HUD glass gets its warmth. `.tint()` colours the glass itself, so a pale tint vanishes and a saturated one
/// reads as a coloured button. Instead, a translucent base layer and a soft glow are painted inside regular glass.
struct Tint: Hashable {
    var baseLight = 0.38
    var baseDark = 0.45
    var glow = 0.6
    var tone = 0.3

    static let current = Tint()
}

/// Songs dropped on the HUD. Renders leave the drop target out, because ImageRenderer draws a placeholder for it, which
/// shows through the see-through glass of the pictures in Settings > HUD.
private struct SongDropTarget: ViewModifier {
    let model: HUDModel
    @Environment(\.renderingPreview) private var renderingPreview

    func body(content: Content) -> some View {
        if renderingPreview {
            content
        } else {
            content.onDrop(of: SongDrop.types, delegate: SongDrop(model: model))
        }
    }
}

struct HUDBackground: ViewModifier {
    let tint: Tint
    let scheme: ColorScheme
    /// The soft shadow around the glass, for the panels that draw their own. A titled window leaves it out: macOS gives
    /// the window a shadow that follows the glass, and the window cuts the glass's shadow off at its smaller corners,
    /// which left a grey band around each corner of the glass.
    var shadow = true
    /// The radius of the glass's corners: the HUD's own, or the one that macOS gives a titled window, for the library.
    var corner: CGFloat = 26
    @Environment(\.renderingPreview) private var renderingPreview
    @Environment(\.glassStandIn) private var glassStandIn

    private static func rgb(_ r: Double, _ g: Double, _ b: Double) -> Color { Color(red: r, green: g, blue: b) }
    // Warm skin tones in light mode, near black warmed with ember in dark mode.
    private static let flesh = rgb(0.97, 0.89, 0.84)
    private static let peach = rgb(0.95, 0.72, 0.62)
    private static let ember = rgb(0.36, 0.09, 0.15)

    private var dark: Bool { scheme == .dark }

    private func color(_ color: Color, _ opacity: Double, glow: Bool = true) -> Color {
        color.mix(with: dark ? .black : .white, by: tint.tone).opacity(min(1, opacity * (glow ? tint.glow : 1)))
    }

    private func radial(_ color: Color, _ center: UnitPoint, _ radius: CGFloat) -> RadialGradient {
        RadialGradient(colors: [color, .clear], center: center, startRadius: 0, endRadius: radius)
    }

    private var base: Color {
        dark ? Color.black.opacity(tint.baseDark) : color(Self.flesh, tint.baseLight, glow: false)
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: corner)
        let painted = content.background {
            ZStack {
                // A neutral grey under the warm layers, so the colours of the desktop behind the glass show less.
                shape.fill(dark ? Color(white: 0.1).opacity(0.3) : Color(white: 0.96).opacity(0.34))
                layers(shape).opacity(0.5).brightness(dark ? -0.4 : 0.4)
            }
        }
        if renderingPreview {
            // ImageRenderer draws neither glass nor what sits inside it, so previews put the layers on a flat stand-in.
            painted.background(shape.fill(Color(white: dark ? 0.2 : 0.97).opacity(glassStandIn))).background { if shadow { GlassShadow(corner: corner, dark: dark) } }
        } else {
            painted.glassEffect(.regular, in: shape).background { if shadow { GlassShadow(corner: corner, dark: dark) } }
        }
    }

    private func layers(_ shape: RoundedRectangle) -> some View {
        ZStack {
            shape.fill(base)
            shape.fill(radial(dark ? color(Self.ember, 0.55) : color(Self.peach, 0.55), .bottomLeading, 300))
        }
    }
}

/// A soft shadow around the glass, blurred once into a picture whose middle stretches with the glass, so the glass can
/// change size without a blur drawn again on each frame. The inside of the glass is cut out of it, so the shadow
/// doesn't darken the glass. The panel leaves `margin` around the widest glass for it.
struct GlassShadow: View {
    let corner: CGFloat
    let dark: Bool

    nonisolated static let blur: CGFloat = 12
    nonisolated static let drop: CGFloat = 6
    nonisolated static var margin: CGFloat { blur * 3 + drop }

    @MainActor private static var cache: [CGFloat: NSImage] = [:]

    var body: some View {
        let cap = Self.margin + corner + 1
        if let image = Self.image(corner: corner) {
            Image(nsImage: image)
                .resizable(capInsets: EdgeInsets(top: cap, leading: cap, bottom: cap, trailing: cap), resizingMode: .stretch)
                .padding(-Self.margin)
                .opacity(dark ? 0.5 : 0.2)
                .allowsHitTesting(false)
        }
    }

    /// The shadow of a glass just larger than its corners, with the room for the shadow around it.
    @MainActor private static func image(corner: CGFloat) -> NSImage? {
        if let image = cache[corner] { return image }
        let scale: CGFloat = 2
        let inner = corner * 2 + 4
        let size = inner + margin * 2
        let pixels = Int((size * scale).rounded(.up))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        let glass = CGRect(x: margin, y: margin, width: inner, height: inner)
        // CoreGraphics counts up from the bottom, so the drop lowers the shadow.
        context.addPath(CGPath(roundedRect: glass.offsetBy(dx: 0, dy: -drop), cornerWidth: corner, cornerHeight: corner, transform: nil))
        context.setFillColor(.black)
        context.fillPath()
        guard let solid = context.makeImage() else { return nil }
        let source = CIImage(cgImage: solid)
        let blurred = source.clampedToExtent().applyingGaussianBlur(sigma: Double(blur * scale)).cropped(to: source.extent)
        guard let shadow = CIContext().createCGImage(blurred, from: source.extent),
              let cut = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        cut.draw(shadow, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        cut.scaleBy(x: scale, y: scale)
        // A point inside the edge of the glass, which its rim covers, so no gap shows between the glass and its shadow.
        cut.setBlendMode(.clear)
        cut.addPath(CGPath(roundedRect: glass.insetBy(dx: 1, dy: 1), cornerWidth: corner - 1, cornerHeight: corner - 1, transform: nil))
        cut.fillPath()
        guard let cg = cut.makeImage() else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: size, height: size))
        cache[corner] = image
        return image
    }
}

/// The first click on a button in the HUD acts on it, instead of only making the panel key.
/// A SwiftUI control in the HUD that a drag adjusts, which the panel leaves the drag to instead of moving with it.
struct KeepsDrag: ViewModifier {
    @State private var token = UUID()

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { HUDPanel.dragKeepers[token] = $0 }
            .onDisappear { HUDPanel.dragKeepers[token] = nil }
    }
}

extension View {
    func keepsDrag() -> some View { modifier(KeepsDrag()) }
}

final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
}

final class HUDPanel: NSPanel {
    /// Tall enough for the large lyrics at their tallest, and for the single card with the stems, which grows up
    /// from where the bottom of the wide glass sits.
    /// Room for the widest glass, 880 points, with its shadow on each side.
    static let size = CGSize(width: 880 + GlassShadow.margin * 2 + 8, height: HUDView.focusMaxHeight + 100)
    /// The glass stays at least this far inside the visible part of its screen.
    static let screenMargin: CGFloat = 12

    /// Only while a key is being picked, so Esc and the arrow keys reach the HUD. The panel is non-activating,
    /// so the app in front stays in front.
    private var takesKeyboard = false
    /// Albums takes the keyboard while it shows, whatever the layout under it takes.
    /// In the library, the HUD takes the keyboard while the pointer is over its glass, as the library's key window.
    override var canBecomeKey: Bool { takesKeyboard || holdsFront || model.libraryShown || dock != nil }
    /// The layout under Albums takes the keyboard too.
    var takesKeys: Bool { takesKeyboard }
    /// While the pointer over the HUD keeps Muskey the active app with another window of Muskey open, the panel is its
    /// key and main window, since an app that becomes active brings its key and main windows in front: Settings or the
    /// notes window came up over the app that was in front.
    var holdsFront = false
    override var canBecomeMain: Bool { holdsFront }

    /// A key typed while the panel holds the front only for the pointer was meant for the app that was in front, and
    /// makes no sound.
    override func noResponder(for eventSelector: Selector) {
        if holdsFront, !takesKeyboard, eventSelector == #selector(NSResponder.keyDown(with:)) { return }
        super.noResponder(for: eventSelector)
    }
    private let model: HUDModel

    init(model: HUDModel) {
        self.model = model
        // Room for the key picker and the record; the transparent margin around the glass lets clicks through.
        super.init(contentRect: NSRect(x: 0, y: 0, width: Self.size.width, height: Self.size.height), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .statusBar
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = FirstClickHostingView(rootView: HUDView(model: model))
    }

    /// `clickable` for a result with a Change Key button, `keyboard` while a key is being picked.
    /// The panel stops being key when it is ordered out after the fade.
    func setInteraction(clickable: Bool, keyboard: Bool) {
        let clickable = clickable && !headless, keyboard = keyboard && !headless
        wantsClicks = clickable
        watchPointer(clickable || albumsOpen)
        updatePassThrough()
        takesKeyboard = keyboard
        // In the library the HUD takes the keyboard only while the pointer is over its glass, so that the library's
        // keys keep working. Nothing playing made it key with the pointer over the albums, and ⌘I and 1 to 4 went to it.
        if keyboard, !docked || overGlass(NSEvent.mouseLocation) { makeKey() }
    }

    /// The panel takes the mouse only while the pointer is over the glass. The window server lets left clicks through
    /// the clear margin around the glass, but not right clicks, which then did nothing anywhere under the panel, and
    /// the pointer over the margin counted as over the HUD, which took its keys.
    private var wantsClicks = false
    private var pointerMonitors: [Any] = []
    /// Albums takes the clicks over the glass while it shows, whatever the layout under it asks for. A listen that
    /// ended under Albums used to turn the clicks off, and they went to the app behind the HUD.
    var albumsOpen = false {
        didSet {
            guard albumsOpen != oldValue, !headless else { return }
            watchPointer(wantsClicks || albumsOpen)
            updatePassThrough()
        }
    }

    func updatePassThrough() {
        // While the button is held after a press on the glass, the panel keeps the mouse, since a fast drag can take
        // the pointer past the edge of the glass before the panel catches up with it.
        // So does a riffle of Albums, which can leave the glass too.
        let held = pressStart != nil || (stagePressed && NSEvent.pressedMouseButtons & 1 != 0)
        let ignore = !held && !((wantsClicks || albumsOpen && !headless) && overGlass(NSEvent.mouseLocation))
        if ignoresMouseEvents != ignore {
            ignoresMouseEvents = ignore
            if TestFlags.has("--log-keys") {
                log("HUD clicks \(ignore ? "pass through" : "taken"), wants clicks \(wantsClicks), glass \(model.glassFrame), pointer \(NSEvent.mouseLocation), frame \(frame)", .debug)
            }
        }
    }

    /// A control that a drag along it moves, like the bar with the song's time, sets this while its drag runs, so
    /// that the drag doesn't move the panel instead.
    static var controlTracksDrag = false
    /// Where the SwiftUI controls that a drag adjusts sit in the panel, like the sliders and the strip of a recording,
    /// in the coordinates of the glass from its top left. A press there keeps its drag.
    static var dragKeepers: [UUID: CGRect] = [:]

    private func onDragKeeper(_ event: NSEvent) -> Bool {
        guard !Self.dragKeepers.isEmpty, let view = contentView else { return false }
        let local = view.convert(event.locationInWindow, from: nil)
        let point = CGPoint(x: local.x, y: view.isFlipped ? local.y : view.bounds.height - local.y)
        return Self.dragKeepers.values.contains { $0.insetBy(dx: -3, dy: -3).contains(point) }
    }
    /// Where the pointer and the panel were when the mouse button went down on the glass.
    private var pressStart: (mouse: NSPoint, origin: NSPoint)?
    /// The mouse button went down on the sleeves of Albums, whose drag riffles through them.
    private var stagePressed = false
    private var draggingPanel = false
    /// For the log: what the press landed on, when it went down, and whether a drag event came after it.
    private var pressHit = ""
    private var pressedAt = Date.distantPast
    private var pressDragged = false
    var log: (String, OSLogType) -> Void = { _, _ in }
    /// Runs on each move of the pointer while the panel takes clicks.
    var pointerMoved: () -> Void = {}
    /// Runs on each move of a drag of the glass, after the panel moved.
    var dragMoved: () -> Void = {}

    /// The press is on the time bar, a little taller than the bar, which seeks with its drag.
    private func onTimeBar(_ event: NSEvent) -> Bool {
        guard let view = contentView else { return false }
        let local = view.convert(event.locationInWindow, from: nil)
        let point = CGPoint(x: local.x, y: view.isFlipped ? local.y : view.bounds.height - local.y)
        return model.scroll.frames.values.contains { $0.region.seeks && $0.frame.insetBy(dx: -2, dy: -4).contains(point) }
    }

    private func onQueue(_ event: NSEvent) -> Bool {
        guard model.backShown, let queue = model.queueFrame, let view = contentView else { return false }
        let local = view.convert(event.locationInWindow, from: nil)
        return queue.contains(CGPoint(x: local.x, y: view.isFlipped ? local.y : view.bounds.height - local.y))
    }

    /// A drag that starts anywhere on the glass moves the panel once the pointer has moved a few points, also from
    /// a button, the key or the record. SwiftUI's window drag gesture never moved this non-activating panel.
    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            if TestFlags.has("--log-keys") { log("HUD press at \(event.locationInWindow), ignores mouse \(ignoresMouseEvents)", .debug) }
            Self.controlTracksDrag = false
            draggingPanel = false
            // Text fields, scroll bars and the time bar keep their drags.
            let hit = contentView?.hitTest(event.locationInWindow)
            let onBar = onTimeBar(event)
            // The list of the queue keeps its drags too, which move songs, and so do the sleeves of Albums, which riffle.
            stagePressed = hit is CabinetInputView
            pressStart = hit is NSControl || hit is NSText || onBar || onQueue(event) || onDragKeeper(event) || stagePressed ? nil : (NSEvent.mouseLocation, frame.origin)
            pressHit = onBar ? "the time bar" : hit.map { String(describing: type(of: $0)).components(separatedBy: "<").first ?? "" } ?? "nothing"
            pressedAt = Date()
            pressDragged = false
        case .leftMouseDragged:
            if !pressDragged {
                pressDragged = true
                log("HUD drag: pressed on \(pressHit), " + (pressStart == nil ? "which keeps the drag" : "the panel follows the drag"), .debug)
            }
            guard let start = pressStart, !Self.controlTracksDrag else { break }
            let mouse = NSEvent.mouseLocation
            let dx = mouse.x - start.mouse.x, dy = mouse.y - start.mouse.y
            if !draggingPanel {
                guard hypot(dx, dy) >= 4 else { break }
                draggingPanel = true
                // The drag sets the new place, so a move that kept the glass on the screen is forgotten.
                pushed = .zero
                heading = nil
            }
            setFrameOrigin(NSPoint(x: start.origin.x + dx, y: start.origin.y + dy))
            dragMoved()
            return
        case .leftMouseUp:
            pressStart = nil
            stagePressed = false
            // A press held this long is usually a drag, so a press without a single drag event means that the
            // system never sent the drag to the panel.
            if !pressDragged, Date().timeIntervalSince(pressedAt) > 0.4 {
                log(String(format: "HUD drag: pressed on %@ for %.1f s, with no drag events", pressHit, Date().timeIntervalSince(pressedAt)), .debug)
            }
            guard draggingPanel else { break }
            draggingPanel = false
            // The button or the record under the pointer would take this release as a click. SwiftUI gets it far
            // outside the panel instead, which ends the press without one.
            let outside = NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: -10000, y: -10000), modifierFlags: event.modifierFlags,
                                             timestamp: event.timestamp, windowNumber: windowNumber, context: nil,
                                             eventNumber: event.eventNumber, clickCount: event.clickCount, pressure: 0)
            if let outside { super.sendEvent(outside) }
            updatePassThrough()
            return
        default: break
        }
        super.sendEvent(event)
    }

    /// The pointer is over the glass now, whatever SwiftUI's hover last said.
    var pointerOverGlass: Bool { isVisible && overGlass(NSEvent.mouseLocation) }
    /// The pointer is on the glass itself, without the margin that takes clicks, as SwiftUI's hover counts it.
    var pointerOnGlass: Bool { isVisible && !model.glassFrame.isEmpty && overGlass(NSEvent.mouseLocation, margin: 0) }

    private func overGlass(_ point: NSPoint, margin: CGFloat = 4) -> Bool {
        let glass = model.glassFrame
        guard !glass.isEmpty else { return true }
        // The glass frame is in the window's coordinates, from its top left.
        let local = CGPoint(x: point.x - frame.minX, y: frame.maxY - point.y)
        return glass.insetBy(dx: -margin, dy: -margin).contains(local)
    }

    /// The pointer moves over other apps while the panel lets it through, and over the panel while it doesn't.
    private func watchPointer(_ on: Bool) {
        guard on != !pointerMonitors.isEmpty else { return }
        if on {
            acceptsMouseMovedEvents = true
            let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged]
            pointerMonitors = [
                NSEvent.addGlobalMonitorForEvents(matching: events) { [weak self] _ in
                    self?.updatePassThrough()
                    self?.pointerMoved()
                },
                NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
                    self?.updatePassThrough()
                    self?.pointerMoved()
                    return event
                },
            ].compactMap { $0 }
        } else {
            pointerMonitors.forEach(NSEvent.removeMonitor)
            pointerMonitors = []
        }
    }

    /// The HUD runs without its window while a request from the phone runs, with Settings > Remote > Hide HUD for
    /// phone actions on: the panel isn't ordered in, and takes neither clicks nor the keyboard.
    var headless = false

    // MARK: In the library

    /// The library window that the HUD sits in, along its bottom, as a child window that moves with it. Nil while the
    /// HUD floats over other apps.
    private(set) weak var dock: LibraryWindow?
    var docked: Bool { dock != nil }
    /// The library window to open in, asked each time the HUD opens: the library while it is the window in front.
    var dockTarget: () -> LibraryWindow? = { nil }

    /// The panel's level and Spaces while it floats over other apps.
    private static let floatingLevel = NSWindow.Level.statusBar
    private static let floatingBehavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

    /// Where the panel sits in the library: centred across the window, with the top of the glass right under the vinyl
    /// cabinet. The glass grows down from there, and the window with it.
    private func dockOrigin(in window: LibraryWindow) -> NSPoint {
        // The glass frame is in the panel's coordinates, from its top left.
        let top = model.glassFrame.height > 0 ? model.glassFrame.minY : frame.height / 2 - HUDView.wideUsualHeight / 2
        return NSPoint(x: (window.frame.midX - frame.width / 2).rounded(), y: (window.hudTop + top - frame.height).rounded())
    }

    /// The panel moves to its place in the library after the glass changed its shape, unless a drag holds it.
    func followDock() {
        guard let dock, pressStart == nil else { return }
        let origin = dockOrigin(in: dock)
        if frame.origin != origin { setFrameOrigin(origin) }
    }

    /// The HUD moves into the library, along its bottom, at the level of normal windows, so that the windows of other
    /// apps cover it with the library.
    func attach(to window: LibraryWindow) {
        if let dock, dock !== window { dock.removeChildWindow(self) }
        dock = window
        model.docked = true
        draggedOut = false
        pushed = .zero
        heading = nil
        level = window.level
        collectionBehavior = [.ignoresCycle, .fullScreenAuxiliary]
        setFrameOrigin(dockOrigin(in: window))
        if isVisible { joinDock(window) }
    }

    /// The HUD joins the library's child windows under the others, like the tag sheet, which stays over it. Added last,
    /// it went over the sheet each time it came back from a drag or a resize of the library.
    func joinDock(_ window: NSWindow) {
        window.addChildWindow(self, ordered: .above)
        for child in window.childWindows ?? [] where child !== self && child.isVisible {
            window.removeChildWindow(child)
            window.addChildWindow(child, ordered: .above)
        }
    }

    /// A HUD that a person dragged somewhere stays there when the library comes in front, until it closes or goes back
    /// into the library. One that the hotkey showed over another app goes back into the library.
    var draggedOut = false

    /// The HUD comes out of the library and floats over other apps: where it is, after a drag, or where it opens over
    /// the app in front, at `home`.
    func detach(home: Bool) {
        guard let window = dock else { return }
        window.removeChildWindow(self)
        dock = nil
        model.docked = false
        level = Self.floatingLevel
        collectionBehavior = Self.floatingBehavior
        guard home else { return }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            let home = Self.home(on: visible, size: frame.size)
            let dragged = Self.dragged
            setFrameOrigin(NSPoint(x: home.x + dragged.dx, y: home.y + dragged.dy))
        }
        keepOnScreen(animated: false)
        if isVisible { orderFrontRegardless() }
    }

    /// A drag of the glass that ends inside the library puts it back in its place.
    func returnToDock() {
        guard let dock else { return }
        let target = NSRect(origin: dockOrigin(in: dock), size: frame.size)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.25
            animator().setFrame(target, display: true)
        } completionHandler: { [weak self] in
            // The drag took the panel out of the window's children, so the window could resize under it.
            guard let self, self.dock === dock, isVisible else { return }
            joinDock(dock)
        }
    }

    /// The glass on the screen, in screen points.
    var glassOnScreen: CGRect? { glassOnScreen(in: frame) }

    func present() {
        guard !headless else { return }
        // A panel that fades out is still up: it fades back in where it is, and the fade's end leaves it alone.
        if fadingOut, isVisible {
            fades += 1
            fadingOut = false
            NSAnimationContext.runAnimationGroup { $0.duration = 0.15; animator().alphaValue = 1 }
            return
        }
        // Already up: leave it where it is, even if the pointer has moved to another screen or the glass was dragged.
        guard !isVisible || alphaValue < 1 else { return }
        draggedOut = false
        // In the library while the library is the window in front, and over the app in front otherwise.
        if let window = dockTarget() {
            attach(to: window)
            if !isVisible { alphaValue = 0 }
            orderFront(nil)
            joinDock(window)
            if isKeyWindow, !overGlass(NSEvent.mouseLocation) { window.makeKey() }
            NSAnimationContext.runAnimationGroup { $0.duration = 0.15; animator().alphaValue = 1 }
            return
        }
        if docked { detach(home: false) }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        pushed = .zero
        heading = nil
        if let visible = screen?.visibleFrame {
            // Where it was dragged to last, on the screen with the pointer, and kept on that screen below.
            let home = Self.home(on: visible, size: frame.size)
            let dragged = Self.dragged
            setFrameOrigin(NSPoint(x: home.x + dragged.dx, y: home.y + dragged.dy))
            if model.screenHeight != visible.height { model.screenHeight = visible.height }
        }
        keepOnScreen(animated: false)
        if !isVisible { alphaValue = 0 }
        orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; animator().alphaValue = 1 }
    }

    /// Where the panel is headed while it moves there.
    private var heading: NSRect?
    /// How far the panel was moved to keep a growing glass on the screen, or to centre karaoke on it. It moves back
    /// once the glass fits where it was, as when karaoke closes.
    private var pushed = CGVector.zero
    /// Karaoke was dragged, and stays where it was dropped instead of being centred again.
    private var karaokeDragged = false

    /// The glass on the screen with the panel at `frame`, from where SwiftUI last laid it out in the panel.
    private func glassOnScreen(in frame: NSRect) -> CGRect? {
        let glass = model.glassFrame
        guard glass.width > 0, glass.height > 0 else { return nil }
        return CGRect(x: frame.minX + glass.minX, y: frame.maxY - glass.maxY, width: glass.width, height: glass.height)
    }

    /// The screen that holds most of the glass.
    private func screen(holding glass: CGRect) -> NSScreen? {
        func overlap(_ screen: NSScreen) -> CGFloat {
            let shared = screen.frame.intersection(glass)
            return shared.isNull ? 0 : shared.width * shared.height
        }
        let best = NSScreen.screens.max { overlap($0) < overlap($1) }
        return best.flatMap { overlap($0) > 0 ? $0 : nil } ?? screen ?? NSScreen.main
    }

    /// Moves the panel so the whole glass is on the screen that holds most of it, when the glass grows, as the large
    /// lyrics do, and back to where it was once the glass shrinks. The large lyrics are sized for that screen, and
    /// karaoke opens in the middle of it, unless it was dragged since it opened. `start` is the place to keep on the
    /// screen in place of where the panel would be without its push.
    func keepOnScreen(animated: Bool, from start: NSRect? = nil) {
        // In the library, the HUD stays in its place along the bottom, and the window keeps it on the screen.
        guard dock == nil else { return }
        if !model.lyricsFocus { karaokeDragged = false }
        let base = heading ?? frame
        let home = start ?? base.offsetBy(dx: -pushed.dx, dy: -pushed.dy)
        guard let glass = glassOnScreen(in: home), let screen = screen(holding: glass) else { return }
        let visible = screen.visibleFrame
        if model.screenHeight != visible.height { model.screenHeight = visible.height }
        // Only once the glass has karaoke's size: it is at least 560 points tall, and the other layouts never are.
        let centred = model.lyricsFocus && !karaokeDragged && glass.height >= 540
            ? CGVector(dx: visible.midX - glass.midX, dy: visible.midY - glass.midY) : .zero
        let inside = Self.offset(keeping: glass.offsetBy(dx: centred.dx, dy: centred.dy), inside: visible, margin: Self.screenMargin)
        // Whole points: the window takes a fractional frame rounded, and a push that it didn't make exactly would bring
        // the HUD back next to its place instead of on it once karaoke closes.
        let move = CGVector(dx: (centred.dx + inside.dx).rounded(), dy: (centred.dy + inside.dy).rounded())
        pushed = move
        let target = home.offsetBy(dx: move.dx, dy: move.dy)
        guard target != base else { return }
        guard animated else {
            heading = nil
            return setFrame(target, display: true)
        }
        heading = target
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.3
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            animator().setFrame(target, display: true)
        }, completionHandler: { [weak self] in
            if self?.heading == target { self?.heading = nil }
        })
    }

    /// A glass dropped partly off the screen moves fully onto it, and stays there as its new place.
    func settleAfterDrag() {
        if model.lyricsFocus { karaokeDragged = true }
        pushed = .zero
        heading = nil
        keepOnScreen(animated: true)
        pushed = .zero
        // Karaoke opens in the middle of the screen each time, so only a drag of the other layouts is kept.
        let target = heading ?? frame
        guard !model.lyricsFocus, let glass = glassOnScreen(in: target), let visible = screen(holding: glass)?.visibleFrame else { return }
        let home = Self.home(on: visible, size: frame.size)
        Self.dragged = CGVector(dx: target.minX - home.x, dy: target.minY - home.y)
    }

    /// ⌘⌥C: the HUD moves back to where it opens when it was never dragged, at the bottom centre of the screen that
    /// holds most of the glass, and forgets the place it was dragged to. Karaoke and the large lyrics are pushed from
    /// there as usual, so karaoke ends in the middle of the screen and the HUD comes back home when it closes.
    func returnHome() {
        if let dock { return setFrameOrigin(dockOrigin(in: dock)) }
        Self.dragged = .zero
        karaokeDragged = false
        guard let glass = glassOnScreen(in: heading ?? frame), let visible = screen(holding: glass)?.visibleFrame else { return }
        let home = NSRect(origin: Self.home(on: visible, size: frame.size), size: frame.size)
        pushed = .zero
        log("HUD back to its home", .info)
        keepOnScreen(animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, from: home)
    }

    /// The glass centred in the panel, at the same height as when the panel was 240 points tall: the place of a HUD
    /// that was never dragged.
    private static func home(on visible: NSRect, size: NSSize) -> NSPoint {
        NSPoint(x: visible.midX - size.width / 2, y: visible.minY + visible.height * 0.14 + 120 - size.height / 2)
    }

    /// How far the HUD was dragged from its home, which it opens at the next time, on any screen.
    private static var dragged: CGVector {
        get {
            let values = UserDefaults.standard.array(forKey: "hudDragged") as? [Double] ?? []
            return values.count == 2 ? CGVector(dx: values[0], dy: values[1]) : .zero
        }
        set { UserDefaults.standard.set([Double(newValue.dx), Double(newValue.dy)], forKey: "hudDragged") }
    }

    /// How far `glass` has to move to sit inside `visible`, `margin` points from its edges, in screen points with y
    /// going up. A glass taller or wider than that keeps its top or its left edge inside.
    static func offset(keeping glass: CGRect, inside visible: CGRect, margin: CGFloat) -> CGVector {
        let area = visible.insetBy(dx: margin, dy: margin)
        func shift(_ low: CGFloat, _ high: CGFloat, within min: CGFloat, _ max: CGFloat, keepHigh: Bool) -> CGFloat {
            if high - low > max - min { return keepHigh ? max - high : min - low }
            if low < min { return min - low }
            if high > max { return max - high }
            return 0
        }
        return CGVector(dx: shift(glass.minX, glass.maxX, within: area.minX, area.maxX, keepHigh: false),
                        dy: shift(glass.minY, glass.maxY, within: area.minY, area.maxY, keepHigh: true))
    }

    func fadeOut(then completion: @escaping () -> Void) {
        fades += 1
        let fade = fades
        fadingOut = true
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.3; animator().alphaValue = 0 }) { [weak self] in
            // A present during the fade took the panel back, and the fade ended without hiding it.
            guard let self, fade == fades else { return }
            fadingOut = false
            completion()
        }
    }

    /// The panel fades out, and a present in the meantime fades it back in.
    private var fadingOut = false
    private var fades = 0
}

/// Stays running with no Dock icon. The hotkey starts a listen, cancels a listen in progress, or closes the result.
/// A result can start a pitch change, which keeps running after the HUD closes.
/// Window managers like rcmd move and resize the window that Accessibility reports as focused. The HUD in the library
/// takes the keyboard while the pointer is over it, and it can't leave the library, so the library is the focused
/// window while the HUD sits in it.
final class MuskeyApplication: NSApplication {
    override func accessibilityFocusedWindow() -> Any? {
        if let panel = keyWindow as? HUDPanel, let library = panel.dock, library.isVisible { return library }
        return super.accessibilityFocusedWindow()
    }
}

@main
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let delegate = AppDelegate()

    static func main() {
        // The process that separates a song with the accurate model, started by Muskey and left running when it quits.
        if CommandLine.arguments.dropFirst().first == "--accurate-worker" { exit(AccurateWorker.run()) }
        if TestFlags.has("--selftest") { exit(PitchSelfTest.run()) }
        // The half or double of Essentia's tempo that people tap along to, for each file after the flag.
        if TestFlags.has("--perceived-tempo") {
            exit(PerceivedTempoCheck.run(Array(CommandLine.arguments.drop { $0 != "--perceived-tempo" }.dropFirst().prefix { !$0.hasPrefix("--") })))
        }
        if TestFlags.has("--links-selftest") { exit(LinkDetailsSelfTest.run()) }
        // The Apple TV link's encodings and cryptography, offline, and a read-only check against a TV that pyatv paired.
        if TestFlags.has("--tv-selftest") { exit(AppleTVSelfTest.run()) }
        if TestFlags.has("--tv-probe") { AppleTVSelfTest.probe() }
        if TestFlags.has("--tv-speaker") { AppleTVSelfTest.speaker() }
        if TestFlags.has("--tv-volume") { AppleTVSelfTest.volume() }
        if TestFlags.has("--jump-selftest") { exit(JumpSelfTest.run()) }
        // The ✕ of downloads: songs of links, the queue, and Keep and Delete of albums, with a stand-in for yt-dlp.
        if TestFlags.has("--download-cancel-selftest") { DownloadCancelSelfTest.run() }
        if TestFlags.has("--playlist-sync-selftest") { PlaylistSyncSelfTest.run() }
        // The duplicate finder on songs made in a temporary folder: copies, re-encodes, edits, other songs and the Trash.
        if TestFlags.has("--duplicates-selftest") { exit(DuplicatesSelfTest.run()) }
        // `--duplicates-scan <folder> [--duplicates-cache <folder>]`: the duplicates of a folder, without the app.
        if let folder = TestFlags.value("--duplicates-scan") { exit(DuplicatesSelfTest.scan(folder, cache: TestFlags.value("--duplicates-cache"))) }
        // The tag sheet, the Downloads tab, the back of the record with the tags of a download and an album's review.
        if let dir = TestFlags.value("--tags-render") {
            MainActor.assumeIsolated { renderTagPreviews(to: dir) }
            exit(0)
        }
        if let dir = TestFlags.value("--jump-render") {
            MainActor.assumeIsolated { renderJumpPreviews(to: dir) }
            exit(0)
        }
        if let dir = TestFlags.value("--presets-render") {
            MainActor.assumeIsolated { renderPresetPreviews(to: dir) }
            exit(0)
        }
        if TestFlags.has("--source-links-selftest") { SourceLinksSelfTest.runAll() }
        if TestFlags.has("--open-in-selftest") { OpenInSelfTest.runAll() }
        // Invented video titles named by the language model and by the rules, side by side.
        if TestFlags.has("--title-model-selftest") { TitleModelSelfTest.runAll() }
        // Tag edits on songs made in a temporary folder: merges, moves, undo, track order, covers and the caches.
        if TestFlags.has("--tags-selftest") { exit(TagEditSelfTest.run(extra: TagEditMac.selfTest)) }
        // The tag table's selection, typing, copy and paste, order and saves, and the downloads that wait for Keep.
        if TestFlags.has("--tags-ui-selftest") { exit(MainActor.assumeIsolated { TagTableSelfTest.run() }) }
        // Singles and Live in the library, and Singles and Live picked in the tag editors.
        if TestFlags.has("--shelves-selftest") { exit(MainActor.assumeIsolated { ShelvesSelfTest.run() }) }
        // Take Out of Playlist and Add to Playlist on files in a temporary music folder.
        if TestFlags.has("--playlist-songs-selftest") { exit(PlaylistSongsSelfTest.run()) }
        // Only the trackpad swipe's checks, which need no window and no sound.
        if TestFlags.has("--swipe-selftest") {
            var failures: Int32 = 0
            TrackpadSwipe.selfTest { ok, line in
                if !ok { failures += 1 }
                print((ok ? "PASS  " : "FAIL  ") + line)
            }
            exit(failures)
        }
        // Only the turn of the riffle's front cover, which needs no window.
        if TestFlags.has("--cabinet-selftest") {
            var failures: Int32 = 0
            MainActor.assumeIsolated {
                CabinetTurnSelfTest.run { ok, line in
                    if !ok { failures += 1 }
                    print((ok ? "PASS  " : "FAIL  ") + line)
                }
                SmartOrderSelfTest.run { ok, line in
                    if !ok { failures += 1 }
                    print((ok ? "PASS  " : "FAIL  ") + line)
                }
            }
            exit(failures)
        }
        if TestFlags.has("--smart-order") { SmartOrderSelfTest.printLibrary() }
        if let link = TestFlags.value("--link-details") { LinkDetailsSelfTest.read(link) }
        if let link = TestFlags.value("--link-reasons") { LinkDetailsSelfTest.reasons(link) }
        if let link = TestFlags.value("--add-album"), let folder = TestFlags.value("--add-album-to") { AlbumAddSelfTest.add(link, into: folder) }
        if let link = TestFlags.value("--add-link"), let folder = TestFlags.value("--add-link-to") { LinkAddSelfTest.run(link, into: folder) }
        if let path = TestFlags.value("--stems-parts") { exit(PlayerStemsTest.runFile(path)) }
        if let path = TestFlags.value("--stems-cache") { exit(CachedStemsTest.runFile(path, speed: TestFlags.value("--speed").flatMap(Double.init) ?? 1)) }
        let app = MuskeyApplication.shared
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    /// The key picker is `model.picking`, on top of any of these: it can open on the first estimate of a listen.
    private enum State { case idle, listening, showing }

    private let model = HUDModel()
    private lazy var panel: HUDPanel = {
        let panel = HUDPanel(model: model)
        panel.log = { [weak self] in self?.log($0, $1) }
        panel.dockTarget = { [weak self] in self?.hudDockTarget() }
        panel.dragMoved = { [weak self] in self?.previewDock() }
        MainActor.assumeIsolated { DockIcon.playerHasSong = { [weak self] in self?.filePlayer.hasSong ?? false } }
        panel.pointerMoved = { [weak self] in
            self?.checkClipboard()
            self?.followPointer()
            self?.model.wave.pointerMoved()
            self?.hoverFocus(moved: true)
        }
        return panel
    }()
    /// When the clipboard was last checked for ⌘V over the HUD.
    private var clipboardCheckedAt = Date.distantPast

    /// Something copied while the pointer rests on the HUD turns ⌘V on or off there, from the pointer's next move.
    private func checkClipboard() {
        guard !hoverKeys.isEmpty, Date().timeIntervalSince(clipboardCheckedAt) > 0.25 else { return }
        clipboardCheckedAt = Date()
        if NSPasteboard.general.changeCount != hoverKeysPasteboard { updateHoverKeys() }
    }
    private var hotKey: HotKey?
    private var state = State.idle {
        // The activity pill shows a song that opens only while the HUD is closed.
        didSet { if state != oldValue { syncActivityPill() } }
    }
    // Bumped whenever a listen starts or ends, so late callbacks from a cancelled one are dropped.
    private var session = 0
    private var tap: SystemAudioTap?
    private var analyzer: KeyAnalyzer?
    private var ticker: Timer?
    private var startedAt = Date()
    /// The song played at some point of the listen, so a pause holds the listen instead of ending it.
    private var listenHeardPlaying = false
    /// When the song of the listen paused, which stopped the recording until it plays again, and that song.
    private var listenPausedAt: Date?
    private var listenPausedSong: [String?]?
    /// The sample rate that the listen's analyzer takes.
    private var listenTapRate: Double = 0
    private var peak: Float = 0
    /// The peak comes with each estimate, so before the first one a quiet listen can't be told from a late start.
    private var estimated = false

    private let pitch = PitchChanger(recordTo: stringOption("--shift-wav"))
    /// A song from another player slowed down, and the song as it is heard while it is.
    private lazy var slow = SlowStream(pitch: pitch)
    /// The player whose song is slowed down: another player taking over stops the slowing.
    private var slowedPlayer: String?
    /// The speed that a slowed song had before it was recorded for a save, which it gets back after it.
    private var speedBeforeRecording: Double?
    /// The player whose song Muskey had to stop slowing, while the red tempo pill shows it.
    private var slowFailedPlayer: String?
    private let statusItem = StatusItem()
    /// The key the running pitch change starts from, kept for the menu bar item after the HUD shows another listen.
    private var shiftBase: DetectedKey?
    /// The key of the song that plays, in the song's own key, for the menu bar: from a listen, from the keys
    /// remembered by song, from Always listening, or from Noiseblend. `song` is the song that Now Playing named, nil
    /// when it named none, `final` is false for an estimate that the end of the listen can still change, and `online`
    /// is true for a key that Noiseblend gave and no listen confirmed yet.
    private var songKey: (song: [String?]?, key: DetectedKey, final: Bool, online: Bool)? {
        didSet {
            if songKey?.key != oldValue?.key { log("menu bar: \(songKey.map(\.key.name) ?? "turntable")", .debug) }
            updateWatching(shown: model.shown)
            refreshStatus()
            // A key found after the notes window opened gives the notes their key signature.
            if let notes = notesWindow.model, let key = songKey?.key, notes.key != key, playsInFilePlayer, filePlayer.current?.path == notes.path {
                notes.key = key
            }
        }
    }

    /// The key that the song is heard in now, with the pitch change, as the menu bar shows it.
    private var currentKey: DetectedKey? {
        songKey.map { model.shown($0.key.transposed(by: model.shift)) }
    }

    // Always listening: a listen without the HUD for each song that plays with no key known.
    private var autoTap: SystemAudioTap?
    private var autoAnalyzer: KeyAnalyzer?
    private var autoSession = 0
    private var autoSong: [String?]?
    /// Listens that each song got without finding a key, so that a song that stays silent isn't listened to over
    /// and over.
    private var autoTries: [[String?]: Int] = [:]
    /// Clears the menu bar's key when Now Playing names no song for 2 seconds.
    private var noSong: DispatchWorkItem?

    private let nowPlaying = NowPlaying()
    /// Plays the files and links that Muskey opens, through Muskey Player.
    private let filePlayer = FilePlayer()
    /// Separates the whole song that Muskey Player plays into the cache, the first time that its stems are used.
    private let stemsCache = StemsCacheBuilder()
    private var cacheSweeper: Timer?
    private static let cacheSweepQueue = DispatchQueue(label: "Muskey cache cleanup", qos: .utility)
    /// The song whose stems were looked up in the cache last. It is looked up again for another song, or once its
    /// separation is done.
    private var stemsCacheLooked: String?
    /// Songs whose whole separation failed, which aren't separated whole again until Muskey quits.
    private var stemsCacheFailed: Set<String> = []
    private let activityPill = ActivityPill()
    private let mini = MiniState()
    private lazy var miniPanel: MiniPlayerPanel = {
        let panel = MiniPlayerPanel(model: model, mini: mini)
        panel.onSkip = { [weak self] in self?.skip($0) }
        panel.naturalSwipes = { [weak self] in self?.prefs.naturalSwipes ?? false }
        panel.onHover = { [weak self] _ in self?.updateMiniKeys() }
        return panel
    }()
    private lazy var locationPanel: OpenLocationPanel = {
        let panel = OpenLocationPanel()
        panel.onOpen = { [weak self] url in
            guard let self else { return }
            addingLocation ? add([url], next: false) : open([url])
        }
        // The album waits in Downloads until Keep, as the link hotkey's albums do.
        panel.onAddAlbum = { link in MainActor.assumeIsolated { _ = AlbumAdder.shared.add(link, review: true) } }
        if Self.logKeys { panel.onLog = { [weak self] in self?.log($0, .debug) } }
        // The HUD takes the keyboard back while a key is picked, and the app that was in front otherwise. Jump to, opened
        // over Open URL, keeps both.
        panel.onClose = { [weak self] in
            guard let self, !MainActor.assumeIsolated({ self.jumpPanel.isShown }) else { return }
            dialogOpen = false
            if model.picking, self.panel.isVisible { return self.panel.makeKey() }
            if NSApp.isActive, !NSApp.windows.contains(where: { $0.isVisible && $0.styleMask.contains(.titled) }),
               let lastOtherApp, lastOtherApp != .current { frontAfterClose(lastOtherApp) }
        }
        return panel
    }()
    private lazy var jumpPanel: JumpPanel = MainActor.assumeIsolated {
        let jump = JumpPanel()
        jump.model.play = { [weak self] target, library in
            guard let self else { return }
            log("jump to: playing \(library.urls(target).count) songs")
            // The library moves to the album of the song or of the album. An artist's songs span many albums, so
            // Artists picks the artist instead, and Albums stays where it was.
            guard case let .artist(id, _, _) = target else { return open(library.urls(target)) }
            open(library.urls(target), follows: false)
            if libraryWindow?.isVisible == true { model.library.followArtist(id) }
        }
        jump.model.queue = { [weak self] target, library in
            self?.log("jump to: adding \(library.urls(target).count) songs to the queue")
            self?.add(library.urls(target), next: false)
        }
        jump.model.reveal = { [weak self] target, library in
            guard let self else { return }
            if case let .artist(id, _, _) = target {
                showLibrary(showHUD: false)
                model.library.revealArtist(id)
            } else if let url = library.urls(target).first {
                showLibrary(reveal: url, showHUD: false)
            }
        }
        jump.model.close = { [weak jump] in jump?.close() }
        if Self.logKeys || TestFlags.has("--log-albums") { jump.onLog = { [weak self] in self?.log($0, .debug) } }
        // The app that was in front gets the keyboard back, unless a window of Muskey shows.
        jump.onClose = { [weak self] in
            guard let self, !locationPanel.isShown else { return }
            dialogOpen = false
            if model.picking, self.panel.isVisible { return self.panel.makeKey() }
            if NSApp.isActive, !NSApp.windows.contains(where: { $0.isVisible && $0.styleMask.contains(.titled) }),
               let lastOtherApp, lastOtherApp != .current { frontAfterClose(lastOtherApp) }
        }
        return jump
    }

    /// Jump to, from its hotkey, J over the HUD and in the library, the menu and the library's button: over the library
    /// window while it is in front, above the HUD while it shows, and near the top of the screen otherwise. It closes
    /// when it shows already. A recording and a save keep the HUD to themselves.
    private func toggleJump() {
        MainActor.assumeIsolated {
            if jumpPanel.isShown { return jumpPanel.close() }
            guard model.mic == nil, model.saving == nil else { return }
            let window = libraryInFront ? libraryWindow : nil
            dialogOpen = true
            jumpPanel.show(over: window, above: window == nil && model.shown && !panel.docked ? panel.glassOnScreen : nil)
        }
    }

    /// Albums' actions, set once: an album plays or goes to the queue, and Settings opens on the music folders.
    private func setUpAlbums() {
        MainActor.assumeIsolated {
            let albums = model.library
            // The album plays from the library, where it is picked already, so the riffle and the grid stay where they
            // are instead of scrolling a grid under the pointer.
            albums.play = { [weak self] album in
                guard let self else { return }
                if RecordingShelf.isRecording(album), let url = album.urls.first {
                    // Played again while Muskey Player still has it from Stop, which doesn't change the file it plays.
                    log("albums: playing the recording \(url.lastPathComponent)")
                    RecordingPlays.markPlayed(url)
                    return open([url], follows: false)
                }
                log("albums: playing an album of \(album.songs.count) songs")
                open(album.urls, follows: false)
            }
            albums.shuffle = { [weak self, weak albums] album in
                guard let self else { return }
                // The album that Muskey Player plays already is shuffled from the song that plays, which plays on.
                if albums?.playOrder(of: album) != nil, reshuffleQueue(album: album) {
                    return log("albums: shuffled an album of \(album.songs.count) songs from the song that plays")
                }
                // Songs played lately come later, and each song leads into the next one.
                let recent = RecentSongs.load().map(\.url.path)
                let items = album.songs.map { song -> SmartShuffle.Item in
                    let name = song.keyName ?? [song.title, album.artist, album.title]
                    let key = self.knownKey(for: name)?.key
                    let sound = LibraryPresets.shared.item(song.url.path)
                    return SmartShuffle.Item(id: song.url.path, artist: song.artist ?? album.artist, album: album.title,
                                             key: self.keptKey != nil ? nil : key.map { ($0.pitchClass, $0.minor) } ?? sound?.key,
                                             bpm: self.keyCache.bpm(for: name).map { $0 * self.bpmScale(of: name) } ?? sound?.bpm, sound: sound?.sound)
                }
                log("albums: shuffling an album of \(album.songs.count) songs")
                open(SmartShuffle.order(items, recent: recent).map { URL(fileURLWithPath: $0) }, follows: false)
            }
            albums.playInOrder = { [weak self, weak albums] album in
                guard let self, albums?.playOrder(of: album) != nil else { return }
                let place = Dictionary(album.songs.enumerated().map { ($1.url.standardizedFileURL.path, $0) }, uniquingKeysWith: { a, _ in a })
                let ids = filePlayer.queue.map { ($0.id, place[$0.url.standardizedFileURL.path] ?? .max) }.sorted { $0.1 < $1.1 }.map(\.0)
                filePlayer.reorder(ids)
            }
            albums.playSong = { [weak self, weak albums] album, index in
                guard let self else { return }
                // A song of an album that plays shuffled plays in that order, which goes on after it.
                if albums?.shuffledOrder(of: album) != nil, album.songs.indices.contains(index),
                   let id = filePlayer.queue.first(where: { $0.url.standardizedFileURL.path == album.songs[index].url.standardizedFileURL.path })?.id
                {
                    log("albums: playing song \(index + 1) of a shuffled album of \(album.songs.count) songs")
                    return playQueued(id)
                }
                log("albums: playing an album of \(album.songs.count) songs from song \(index + 1)")
                open(album.urls, start: index, follows: false)
            }
            albums.songKey = { [weak self] album, song in self?.knownKey(for: song.keyName ?? [song.title, album.artist, album.title])?.key }
            albums.songTempo = { [weak self] album, song in
                self?.knownTempo(for: song.keyName ?? [song.title, album.artist, album.title])?.bpm ?? song.bpm
            }
            albums.onMoveSongs = { [weak self] files, names, from, to, action in self?.moveSongs(files, names: names, from: from, to: to, action: action) }
            // The back of a turned cover marks the song that Muskey Player plays.
            model.$queue.combineLatest(model.$queueCurrent).map { queue, id in queue.first { $0.id == id }?.url }.removeDuplicates()
                .sink { [weak albums] url in albums?.playing = url }
                .store(in: &prefChanges)
            // Presets marks the preset that plays, once the player has the song that the queue moved to.
            // What was said about the song can also change in the editor or on another device.
            model.$queue.map { _ in }.merge(with: model.$queueCurrent.map { _ in }, LibraryPresets.shared.$list.map { _ in }).receive(on: DispatchQueue.main)
                .sink { [weak self] in self?.syncPlayingPreset() }
                .store(in: &prefChanges)
            // It lists an album's songs in the order that Muskey Player plays them, while they are all that it has.
            model.$queue.map { $0.map { $0.url.isFileURL ? $0.url.standardizedFileURL.path : $0.url.absoluteString } }.removeDuplicates()
                .sink { [weak albums] paths in albums?.playOrder = paths }
                .store(in: &prefChanges)
            albums.queue = { [weak self] album, next in
                self?.log("albums: \(next ? "playing next" : "adding to the queue") an album of \(album.songs.count) songs")
                self?.add(album.urls, next: next)
            }
            albums.queueable = { [weak self] in self?.filePlayer.hasSong ?? false }
            albums.playPreset = { [weak self] preset in
                guard let self, let reason = playPreset(preset.id) else { return }
                showSongsPill(.songsFailed(reason))
            }
            albums.onEditPreset = { [weak self] preset in
                preset.preview.hold = { [weak self] in
                    await withCheckedContinuation { done in
                        if let self { self.nowPlaying.pauseOthers { done.resume(returning: $0) } } else { done.resume(returning: false) }
                    }
                }
                preset.preview.release = { [weak self] in self?.nowPlaying.playOn() }
                PresetSheet.shared.show(preset, over: self?.libraryWindow?.isVisible == true ? self?.libraryWindow : nil)
            }
            albums.onPresetNote = { [weak self] note in self?.showSongsPill(.songsMoved(note, show: false)) }
            PresetSheet.shared.onShown = { [weak self] shown in self?.dialogOpen = shown }
            albums.close = { [weak self] in self?.closeLibrary() }
            albums.menuShown = { [weak self] shown in self?.dialogOpen = shown }
            OutLinkMenu.shown = { [weak self] shown in self?.dialogOpen = shown }
            OutLinkMenu.places = { [weak self] subjects, file in self?.libraryPlaces(subjects, file: file) ?? [] }
            setUpTagEditor()
            model.onLibraryClose = { [weak self] in self?.closeLibrary() }
            model.onLibraryRecentPlay = { [weak self] song in self?.model.onRecentPlay(song) }
            albums.openSettings = { [weak self] in
                SettingsRoute.shared.pane = .library
                self?.settingsWindow.show()
            }
            if Self.logKeys || TestFlags.has("--log-albums") { albums.log = { [weak self] in self?.log($0, .debug) } }
            albums.$view.dropFirst().removeDuplicates().sink { [weak self] view in
                // Songs that another Mac measured since come with their tags, which nothing tells the presets about.
                if view == .presets { LibraryPresets.shared.refresh() }
                guard let self, view == .recents, model.libraryShown || libraryWindow?.isVisible == true else { return }
                showLibraryRecents()
            }.store(in: &prefChanges)
            // Published before the change, so the keys over the HUD are read again on the next turn.
            model.$libraryShown.dropFirst().removeDuplicates().sink { [weak self] _ in
                DispatchQueue.main.async { self?.updateHoverKeys() }
            }.store(in: &prefChanges)
            // A recording or a save takes the whole HUD until it ends, and Albums closes under it.
            model.$mic.map { $0 != nil }.combineLatest(model.$saving.map { $0 != nil }).map { $0 || $1 }.removeDuplicates().filter { $0 }
                .sink { [weak self] _ in DispatchQueue.main.async { self?.closeAlbums() } }
                .store(in: &prefChanges)
            watchDockedKeys()
            // The HUD's own key events reach Albums with the pointer anywhere, and the keys over the HUD with the pointer on it.
            albumsKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                // The HUD in the library has the keyboard while the pointer is over it, and ⌘W and ⌘L still close the
                // library from there.
                if panel.docked, event.window === panel, event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
                   [kVK_ANSI_W, kVK_ANSI_L].contains(Int(event.keyCode))
                {
                    return handleAlbumsKey(Int(event.keyCode), flags: .command, inWindow: true) ? nil : event
                }
                // The library window takes the same keys, with the pointer anywhere.
                if let window = libraryWindow, event.window === window {
                    // Downloads types into its cells, and the field of a cell takes its own keys.
                    if model.library.view == .downloads {
                        switch DownloadsList.shared.handle(event, in: window) {
                        case .used: return nil
                        case .field: return event
                        case .library: break
                        }
                    }
                    let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
                    return handleAlbumsKey(Int(event.keyCode), flags: flags, inWindow: true) ? nil : event
                }
                guard event.window === panel, model.libraryShown, model.mic == nil, model.saving == nil else { return event }
                if model.library.view == .downloads {
                    switch DownloadsList.shared.handle(event, in: panel) {
                    case .used: return nil
                    case .field: return event
                    case .library: break
                    }
                }
                let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
                if Self.logKeys { log("albums: key \(event.keyCode)\(event.isARepeat ? " repeat" : "") from the HUD's key events", .debug) }
                return handleAlbumsKey(Int(event.keyCode), flags: flags) ? nil : event
            }
        }
    }

    /// ⌘I and Edit Tags… open the tag sheet over the library, and the link hotkey's downloads wait in the Downloads
    /// tab until Keep, with their tags on the back of the record once they downloaded.
    private func setUpTagEditor() {
        MainActor.assumeIsolated {
            let albums = model.library
            // Singles and Live open as songs of several albums, which a save never numbers as one album.
            albums.editTags = { [weak self] album in self?.editTags(album.urls, title: album.title, album: album.shelf == nil, shelf: album.shelf) }
            albums.setCover = { [weak self] album, data in self?.setCover(data, of: album) }
            TagSheet.shared.onShown = { [weak self] shown in self?.dialogOpen = shown }
            TagSheet.shared.onKeepAlbum = { [weak self] id in self?.keepAlbumDownload(id) }
            TagSheet.shared.onRemoveAlbum = { [weak self] id in self?.removeAlbumDownload(id) }
            TagSheet.shared.onShowAlbum = { [weak self] file, album, artist, titles in
                guard let self, libraryWindow?.isVisible == true else { return }
                model.library.showSaved(file, album: album, artist: artist, titles: titles)
            }
            let waiting = WaitingDownloads.shared
            waiting.onMoved = { from, to in TagEditorApp.moved(from: from, to: to) }
            waiting.onKept = { _ in WebRemote.shared.forgetFolderIndex() }
            let downloads = DownloadsList.shared
            downloads.onKept = { [weak self] urls in self?.downloadsKept(urls) }
            downloads.onNoLibrary = { [weak self] in self?.linkActivity = .noLibrary }
            downloads.$count.removeDuplicates().sink { [weak self] count in self?.model.waitingDownloads = count }.store(in: &prefChanges)
            downloads.table.$editing.map { $0 != nil }.removeDuplicates().sink { [weak self] editing in self?.tagsTyping = editing }.store(in: &prefChanges)
            albums.$view.removeDuplicates().receive(on: RunLoop.main).sink { [weak self] _ in self?.updateHoverKeys() }.store(in: &prefChanges)
            downloads.refresh()
            model.onDownloads = { [weak self] in self?.showDownloads() }
            model.onRecentEditTags = { [weak self] song in
                guard let file = song.file else { return }
                self?.editTags([file], title: song.title, album: false)
            }
            model.onAlbumEditTags = { [weak self] index in
                guard let self, let album = model.album else { return }
                if let index, album.songs.indices.contains(index), let file = album.songs[index].file {
                    editTags([file], title: album.songs[index].title, album: false, shelf: album.shelf)
                } else {
                    editTags(album.songs.compactMap(\.file), title: album.name, album: album.shelf == nil, shelf: album.shelf)
                }
            }
            model.onTagsTyping = { [weak self] in self?.loopTyping($0) }
            model.onTagsKeep = { [weak self] values in self?.keepTags(values) }
            model.onTagsClose = { [weak self] in self?.closeTags() }
            LinkAdder.shared.waiting = { WaitingDownloads.shared }
            LinkAdder.shared.onWaiting = { [weak self] url in self?.downloadWaits(url) }
            AlbumAdder.shared.onWritten = { job in TagEditorApp.albumWritten(job) }
        }
    }

    /// ⌘I in the library: the album in front, the selected song of Recents, or the preset picked in Presets.
    private func editSelectedTags() {
        MainActor.assumeIsolated {
            let albums = model.library
            switch albums.view {
            case .albums, .artists, .hidden:
                guard let album = albums.frontAlbum else { return }
                editTags(album.urls, title: album.title, album: album.shelf == nil, shelf: album.shelf)
            case .recents:
                guard let id = model.recentsSelection, let song = model.recents.first(where: { $0.id == id }), let url = song.file else { return }
                editTags([url], title: song.title, album: false)
            case .presets:
                if let preset = albums.presetPicked { albums.editPreset(preset) }
            case .downloads, .recordings:
                break
            }
        }
    }

    /// The tag sheet for songs, over the library window.
    private func editTags(_ urls: [URL], title: String, album: Bool, shelf: AlbumShelf? = nil) {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return }
        log("tags: the tag sheet for \(files.count) songs")
        Task { @MainActor [weak self] in
            let sheet = await TagEditorApp.sheet(for: files, title: title, album: album, shelf: shelf)
            guard let self else { return }
            TagSheet.shared.show(sheet, over: libraryWindow?.isVisible == true ? libraryWindow : nil)
        }
    }

    /// An image dropped or pasted on a sleeve: the cover of every song of the album.
    private func setCover(_ data: Data, of album: MacAlbum) {
        // The songs of Singles and Live each keep the cover of the single they came from.
        guard album.shelf == nil else { return log("tags: no cover for the songs of \(album.title)") }
        Task { @MainActor [weak self] in
            let result = await TagEditorApp.setCover(data, of: album.urls)
            self?.log("tags: a new cover for \(result?.done.count ?? 0) songs of an album")
        }
    }

    /// The library on its Recordings tab, from All recordings in the menu bar's Recordings menu.
    private func showRecordings() {
        MainActor.assumeIsolated {
            showLibrary(showHUD: false)
            model.library.view = .recordings
        }
    }

    /// The library on its Downloads tab.
    private func showDownloads() {
        MainActor.assumeIsolated {
            showLibrary(showHUD: false)
            model.library.view = .downloads
        }
    }

    /// A song of the link hotkey downloaded and waits for Keep: it plays at once, and its tags show on the back of the
    /// record. With Play downloaded songs off, it only waits in Downloads, with its pill and the count on the HUD.
    private func downloadWaits(_ url: URL) {
        MainActor.assumeIsolated {
            guard Preferences.shared.playDownloads else { return log("downloads: the song waits in Downloads without playing") }
            open([url])
            guard let song = WaitingDownloads.shared.song(at: url) else { return }
            Task { @MainActor [weak self] in
                guard let self, let draft = await TagEditorApp.draft(for: song) else { return }
                model.queueShown = false
                model.albumShown = false
                model.backSide = .queue
                model.tagsDraft = draft
                log("tags: the back of the record shows the tags of a download")
            }
        }
    }

    /// Return or ⌘↩ on the back of the record writes the tags into the waiting song and keeps it in the library.
    private func keepTags(_ values: [TagField: String]) {
        guard let draft = model.tagsDraft else { return }
        model.tagsDraft = nil
        MainActor.assumeIsolated {
            DownloadsList.shared.write(draft.id, values: values, keep: true)
        }
    }

    /// Escape on the back of the record: it turns back, and the tags stay as they are.
    private func closeTags() {
        guard model.tagsDraft != nil else { return }
        model.tagsDraft = nil
        if loopTyping { loopTyping(false) }
        log("tags: the back of the record turned back")
    }

    /// Songs were kept in the library from Downloads.
    private func downloadsKept(_ urls: [URL]) {
        log("downloads: \(urls.count) songs kept in the library")
        if let draft = model.tagsDraft, MainActor.assumeIsolated({ WaitingDownloads.shared.song(draft.id) == nil }) { model.tagsDraft = nil }
    }

    /// Keep in the review of an album: its songs move into the library.
    private func keepAlbumDownload(_ id: String) {
        MainActor.assumeIsolated {
            let ids = WaitingDownloads.shared.songs.filter { $0.album == id }.map(\.id)
            log("downloads: keeping an album of \(ids.count) songs")
            DownloadsList.shared.keep(ids)
        }
    }

    /// Remove in the review of an album: its download stops and its songs go to the Trash.
    private func removeAlbumDownload(_ id: String) {
        MainActor.assumeIsolated {
            AlbumAdder.shared.cancel(id)
            DownloadsList.shared.remove(WaitingDownloads.shared.songs.filter { $0.album == id }.map(\.id))
            TagEditorApp.forgetReview(id)
            log("downloads: removed the download of an album")
        }
    }

    private var albumsKeyMonitor: Any?
    private var dockedKeyMonitor: Any?

    /// The HUD in the library has the keyboard while the pointer is over its glass. The keys over the HUD are hotkeys,
    /// and the ones that reach it as its own key events instead, like the arrows while Muskey is the app in front, take
    /// the same path. The key picker's own monitor, while it runs, takes them first.
    private func watchDockedKeys() {
        dockedKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self, panel.docked, event.window === panel, keyMonitor == nil, !model.libraryShown else { return event }
            let code = Int(event.keyCode)
            if event.type == .keyUp {
                releaseKey(code)
                return event
            }
            let flags = event.modifierFlags
            let modifiers = (flags.contains(.command) ? cmdKey : 0) | (flags.contains(.shift) ? shiftKey : 0)
                | (flags.contains(.option) ? optionKey : 0) | (flags.contains(.control) ? controlKey : 0)
            guard !loopTyping, let action = hoverActions.first(where: { $0.key.code == code && $0.key.modifiers == modifiers })?.value
            else { return event }
            if event.isARepeat {
                if heldKey?.code == code { holdKey() }
                return nil
            }
            if Self.logKeys { log("library: key \(code) for the HUD from its own key events", .debug) }
            action()
            return nil
        }
    }

    /// ⌘L, the vinyl cabinet buttons and the menus open the library window, or close it while it is the window in
    /// front.
    /// ⌘L and File > Library: the library opens, with the HUD along its bottom, or closes and leaves the HUD floating.
    @objc private func showAlbums() {
        MainActor.assumeIsolated { libraryInFront ? closeLibrary(keepingHUD: true) : showLibrary() }
    }

    /// ⌘↩ in the library and File > Show in Library: the album of the song that Muskey Player plays.
    @objc private func showPlayingInLibrary() {
        guard let url = playingFile else { return }
        log("library: showing the song that plays")
        showInLibrary(url)
    }

    /// The file of the queue's song that plays, which the back of a turned cover marks too. Nil for a link.
    private var playingFile: URL? {
        guard filePlayer.hasSong, let url = model.queue.first(where: { $0.id == model.queueCurrent })?.url, url.isFileURL else { return nil }
        return url
    }

    /// Show in Library, on the pill of a song or an album that was added: the library opens on its album.
    private func showInLibrary(_ url: URL) {
        MainActor.assumeIsolated {
            // A download that waits for Keep shows in the Downloads tab.
            if WaitingDownloads.shared.holds(url) {
                showLibrary(showHUD: false)
                model.library.view = .downloads
                DownloadsList.shared.select(url)
                return
            }
            showLibrary(reveal: url)
        }
    }

    /// Where a song, its album, its playlists and its artist are in the library: by the song's file, or by the names of a song
    /// that another player plays. Before the library was read once, a file of the music folders leads there as well.
    @MainActor private func libraryPlaces(_ subjects: [LinkSubject], file: URL?) -> [LibraryPlace] {
        let song = subjects.first { $0.kind == .song }, album = subjects.first { $0.kind == .album }, artist = subjects.first { $0.kind == .artist }
        let found = LibraryPlaces.find(song: song, album: album, artist: artist, file: file, in: model.library.libraryAlbums)
        var places: [LibraryPlace] = []
        if !model.library.libraryAlbums.isEmpty {
            if let song = found.song { places.append(LibraryPlace(kind: .song, title: song.title) { [weak self] in self?.showInLibrary(song.url) }) }
            for album in found.albums {
                guard let url = album.songs.first?.url else { continue }
                places.append(LibraryPlace(kind: PlaylistSongs.isPlaylist(album.source) ? .playlist : .album, title: album.title) { [weak self] in self?.showInLibrary(url) })
            }
            if let name = found.artist { places.append(artistPlace(name)) }
        } else if let file, prefs.remoteFolders.contains(where: { realPath(file.path).hasPrefix(realPath($0) + "/") }) {
            if let song { places.append(LibraryPlace(kind: .song, title: song.title) { [weak self] in self?.showInLibrary(file) }) }
            if let album { places.append(LibraryPlace(kind: .album, title: album.title) { [weak self] in self?.showInLibrary(file) }) }
            if let artist { places.append(artistPlace(artist.title)) }
        }
        return places
    }

    @MainActor private func artistPlace(_ name: String) -> LibraryPlace {
        LibraryPlace(kind: .artist, title: name) { [weak self] in
            self?.showLibrary()
            self?.model.library.revealArtist(name.lowercased())
        }
    }

    /// The vinyl cabinet hotkey, from any app: opens the library window, or closes it while it is the window in front,
    /// leaving the HUD floating as ⌘L does.
    private func toggleCabinet() {
        MainActor.assumeIsolated { libraryInFront ? closeLibrary(keepingHUD: true) : showLibrary() }
    }

    // MARK: Library window

    /// The library window, made the first time it opens.
    private var libraryWindow: LibraryWindow?
    /// The library opens with the HUD along its bottom: the HUD that opens until then goes in the library, also while
    /// macOS hasn't made Muskey the active app yet.
    private var dockingUntil = Date.distantPast

    /// The library is open and is the window in front, with the keyboard, or the main window under the HUD.
    /// The library is the window in front: Muskey is the app in front, with the library as its key or main window and
    /// no other window over it. A hover over the HUD's waveform makes Muskey active while another app's window covers
    /// the library, so `NSApp.isActive` alone can't tell.
    private var libraryInFront: Bool { libraryCovered == nil }

    /// Why the library isn't the window in front, for the log, or nil when it is. The HUD docked in the library takes
    /// the library's level, so it is one of the windows over the library's middle that count as the library.
    private var libraryCovered: String? {
        guard let window = libraryWindow, window.isVisible else { return "the library is closed" }
        guard window.isKeyWindow || window.isMainWindow else { return "the library is neither the key nor the main window" }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier else {
            return "another app is in front"
        }
        let library = Set([window.windowNumber] + (window.childWindows ?? []).map(\.windowNumber))
        guard let top = Self.topWindow(over: window.frame) else { return "no window shows at the library's middle" }
        return library.contains(top) ? nil : "another window covers the library"
    }

    /// The window of normal level in front at the middle of a frame, from the window server's list, front to back.
    private static func topWindow(over frame: NSRect) -> Int? {
        guard let primary = NSScreen.screens.first,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        // The window server's frames start at the top left of the main screen.
        let point = CGPoint(x: frame.midX, y: primary.frame.maxY - frame.midY)
        for info in list where (info[kCGWindowLayer as String] as? Int) == 0 {
            guard let bounds = info[kCGWindowBounds as String] as? NSDictionary, let rect = CGRect(dictionaryRepresentation: bounds),
                  rect.contains(point), (info[kCGWindowAlpha as String] as? Double ?? 1) > 0
            else { continue }
            return info[kCGWindowNumber as String] as? Int
        }
        return nil
    }

    private func makeLibraryWindow() -> LibraryWindow {
        if let libraryWindow { return libraryWindow }
        let window = LibraryWindow(content: LibraryWindowView(model: model))
        window.onMinimize = { [weak self] in self?.minimizeToMini(fromLibrary: true) }
        libraryObservers = [
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.libraryClosed() }
            },
            NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.libraryBecameKey() }
            },
        ]
        libraryWindow = window
        return window
    }

    /// Opens the library window in front, with the HUD along its bottom: the HUD that floats moves into it, and a
    /// hidden one shows there with the key of Muskey Player's song, or with the sources and the buttons that open a
    /// song. `reveal` brings the album of a song or of an album folder to the front.
    private func showLibrary(reveal url: URL? = nil, showHUD: Bool = true) {
        MainActor.assumeIsolated {
            let window = makeLibraryWindow()
            let opening = !window.isVisible
            if opening {
                model.library.open()
                if model.library.view == .recents { showLibraryRecents() }
                if model.library.view == .presets { LibraryPresets.shared.refresh() }
            }
            if let url { model.library.reveal(url) }
            miniFolded = nil
            NSApp.setActivationPolicy(.regular)
            // The window shows on the Space in front before Muskey becomes the active app: activating an app with no
            // window on that Space switches to a Space where it has one.
            if opening { window.orderFrontRegardless() }
            NSApp.takeFocus()
            dockingUntil = Date().addingTimeInterval(2)
            window.makeKeyAndOrderFront(nil)
            if opening { log("library: shown") }
            // Someone is at the Mac, so a HUD that ran hidden for the phone shows from now on.
            if panel.headless { revealHeadless() }
            if model.shown {
                if !panel.docked {
                    panel.attach(to: window)
                    fitLibrary(animated: !opening)
                    if !opening { log("library: the HUD that floated went into the library") }
                }
            } else if showHUD {
                // Opening the library never listens to another app's sound: it shows the sources, where Live system
                // sound or the hotkey starts a listen. A song of Muskey Player shows its key, read from its file, and a
                // pitch change or a kept key shows the key picker.
                if state == .idle, listenFile != nil || fileStarting || (pitchActive && changesNeedPitch) || keptKey != nil {
                    listenToSystem()
                } else {
                    showSources()
                }
            }
            syncMini()
        }
    }

    /// A person came back to the library, with a click on it, the Dock or ⌘Tab: the HUD that the hotkey showed over
    /// another app goes back into it. One that the person dragged out stays where they left it.
    private func libraryBecameKey() {
        guard let window = libraryWindow, window.isVisible, model.shown, !panel.docked, !panel.draggedOut, !panel.headless,
              model.mic == nil, model.saving == nil
        else { return }
        panel.attach(to: window)
        fitLibrary(animated: true)
        log("library: the HUD went back into the library")
    }

    /// Karaoke blurs the whole screen, over the library too, so the HUD in the library comes out above the blur while
    /// karaoke lasts, and goes back into the library once karaoke closes.
    private var karaokeLeftLibrary = false
    private func karaokeLeavesLibrary(_ on: Bool) {
        if on, let window = panel.dock {
            karaokeLeftLibrary = true
            panel.detach(home: false)
            window.fitHUD(nil, animated: false)
            log("library: the HUD comes out of the library for karaoke")
        } else if !on, karaokeLeftLibrary {
            karaokeLeftLibrary = false
            // Published before the change: the glass takes its size from before karaoke on the next turn.
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = libraryWindow, window.isVisible, model.shown, !panel.docked else { return }
                panel.attach(to: window)
                fitLibrary(animated: false)
                log("library: the HUD went back into the library after karaoke")
            }
        }
    }

    /// ⌘W, the close button and the vinyl cabinet hotkey close the library window. The song plays on.
    /// `keepingHUD` is for ⌘L, which toggles the library: the HUD in it stays and floats where it was. ⌘W and the
    /// close button close the HUD with the library.
    private func closeLibrary(keepingHUD: Bool = false) {
        libraryClosesKeepingHUD = keepingHUD
        libraryWindow?.performClose(nil)
        libraryClosesKeepingHUD = false
    }
    private var libraryClosesKeepingHUD = false

    /// The library closed: the HUD in it closes with it, except over a recording or a save, which keep their HUD, and
    /// then it floats. After ⌘L it floats in any case, narrowing to its size over other apps.
    private func libraryClosed() {
        guard let window = libraryWindow else { return }
        MainActor.assumeIsolated {
            model.library.closed()
            PresetSheet.shared.close(refocus: false)
        }
        if panel.docked {
            if libraryClosesKeepingHUD, model.shown {
                withAnimation(Self.glassResize) { panel.detach(home: false) }
                panel.draggedOut = true
                log("library: closed with ⌘L, the HUD stays")
            } else {
                panel.detach(home: false)
                if model.mic == nil, model.saving == nil, state != .idle { dismiss() }
            }
        }
        window.fitHUD(nil, animated: false)
        log("library: closed")
        DispatchQueue.main.async { [weak self] in
            self?.refreshDockIcon()
            self?.syncMini()
            self?.releaseLibrary()
        }
    }

    /// The observers of the library window, removed with it.
    private var libraryObservers: [NSObjectProtocol] = []

    /// A closed library lets go of its window and of the views in it, so nothing in it draws or updates while it is
    /// closed. The next one is a new window, which opens on the Space in front: macOS keeps a window that was only
    /// ordered out on the Space where it showed last, and switched back to that Space to show it again.
    private func releaseLibrary() {
        guard let window = libraryWindow, !window.isVisible, !window.isMiniaturized else { return }
        for observer in libraryObservers { NotificationCenter.default.removeObserver(observer) }
        libraryObservers = []
        // The new window takes the saved frame, which needs the name to be free.
        window.saveFrame(usingName: LibraryWindow.frameName)
        window.setFrameAutosaveName("")
        window.contentView = nil
        libraryWindow = nil
        log("library: window released")
    }

    /// Where the HUD opens: in the library while the library is the window in front, or while it opens.
    private func hudDockTarget() -> LibraryWindow? {
        let opening = Date() < dockingUntil
        guard let window = libraryWindow, window.isVisible, opening || libraryInFront else { return nil }
        window.fitHUD(model.glassFrame.height > 0 ? model.glassFrame.height : HUDView.wideUsualHeight, animated: !opening)
        return window
    }

    /// The library reaches down to the bottom of the HUD's glass in it. The HUD leaves the window while it resizes, since
    /// a child window moves with the bottom edge of its window, and the glass keeps its top under the vinyl cabinet.
    private func fitLibrary(animated: Bool) {
        guard let window = panel.dock, window.isVisible else { return }
        let height = model.glassFrame.height > 0 ? model.glassFrame.height : HUDView.wideUsualHeight
        window.removeChildWindow(panel)
        window.fitHUD(height, animated: animated)
        panel.followDock()
        if panel.isVisible { panel.joinDock(window) }
    }

    /// The HUD closed in the library, which gives up the room it had along the bottom.
    private func hudLeftLibrary() {
        guard let window = panel.dock else { return }
        panel.detach(home: false)
        window.fitHUD(nil, animated: true)
    }

    /// A drag that takes the HUD out of the library leaves it floating where it was dropped, and the library gives up
    /// its room. A floating HUD dropped on the library, with no other window between them, goes along its bottom.
    /// Returns true when the drag ended in the library.
    private func dockAfterDrag() -> Bool {
        defer { endDockPreview() }
        guard let window = libraryWindow, window.isVisible, let glass = panel.glassOnScreen else {
            panel.draggedOut = true
            return false
        }
        if panel.docked {
            if (dockedDragZone ?? window.frame).contains(NSPoint(x: glass.midX, y: glass.midY)) {
                panel.returnToDock()
                return true
            }
            panel.draggedOut = true
            // The glass narrows to its size over other apps as the library gives up its room, rather than at once.
            withAnimation(Self.glassResize) { hudLeftLibrary() }
            log("library: the HUD was dragged out of the library")
            return false
        }
        let under = NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: panel.windowNumber)
        guard under == window.windowNumber, model.mic == nil else {
            panel.draggedOut = true
            return false
        }
        panel.attach(to: window)
        fitLibrary(animated: true)
        log("library: the HUD was dropped on the library")
        return true
    }

    /// Whether the drag of the HUD that runs would put it in the library if it ended now, nil while no drag runs.
    private var dockPreview: Bool?
    /// The library's frame when a drag of the HUD in it started, with the HUD's room along its bottom. The HUD goes
    /// back in while its glass is over that frame, also after the library gave up the room during the drag, so that a
    /// person who changed their mind can drag it back to its place before letting go.
    private var dockedDragZone: NSRect?

    /// While the HUD is dragged, the library shows what a drop would do, with the same rules as `dockAfterDrag`. Where
    /// the HUD would go in, the library grows to its height and lights the place it goes. Where it would come out, the
    /// library gives up its room. Each change taps the trackpad.
    private func previewDock() {
        guard let window = libraryWindow, window.isVisible, let glass = panel.glassOnScreen else { return }
        let first = dockPreview == nil
        // A window resizes with its children, so the HUD leaves the library's children while it is dragged.
        if first, panel.docked {
            window.removeChildWindow(panel)
            dockedDragZone = window.frame
        }
        let docks: Bool
        if panel.docked {
            docks = (dockedDragZone ?? window.frame).contains(NSPoint(x: glass.midX, y: glass.midY))
        } else {
            let under = NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: panel.windowNumber)
            docks = under == window.windowNumber && model.mic == nil
        }
        guard docks != dockPreview else { return }
        dockPreview = docks
        // The start of a drag that changes nothing yet only lights the place of a HUD that is in the library.
        if !first || docks != panel.docked {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            log(docks ? "library: a drop would put the HUD in the library" : "library: a drop would take the HUD out of the library", .debug)
        }
        withAnimation(.spring(duration: 0.3)) { model.dockZone = docks }
        // A floating glass is about as tall as it is in the library, which fits its height again once it is in.
        let height = model.glassFrame.height > 0 ? model.glassFrame.height : HUDView.wideUsualHeight
        window.fitHUD(docks ? height : nil, animated: true, smooth: true)
    }

    private func endDockPreview() {
        dockedDragZone = nil
        guard dockPreview != nil else { return }
        dockPreview = nil
        withAnimation(.easeOut(duration: 0.2)) { model.dockZone = false }
    }

    /// The HUD in the library takes the keyboard from the library while the pointer is over its glass, so that its keys
    /// work as they do over the HUD on the screen, and gives it back when the pointer leaves. Only while the library is
    /// the window in front.
    private func dockedKeyboard() {
        guard let window = panel.dock, window.isVisible, window.isKeyWindow || panel.isKeyWindow else { return }
        if model.hovering, !panel.isKeyWindow {
            panel.makeKey()
            if Self.logKeys { log("library: the HUD takes the keyboard", .debug) }
        } else if !model.hovering, panel.isKeyWindow {
            window.makeKey()
            if Self.logKeys { log("library: the keyboard goes back to the library", .debug) }
        }
    }

    /// Muskey shows in the Dock while a window of its own is open, like the library or Settings, and while Muskey Player
    /// has a song, playing or paused.
    private func refreshDockIcon() {
        MainActor.assumeIsolated { DockIcon.refresh() }
    }

    /// The vinyl cabinet opens in the library window, which has taken its place in the HUD.
    private func openAlbums() { showLibrary() }

    /// Albums closes from every path: Escape, its ✕, ⌘L, an album that plays, the HUD hiding, a recording or a save.
    /// The glass shrinks back to the layout under it, and the keyboard goes back to the app in front when that layout
    /// doesn't take it.
    private func closeAlbums() {
        MainActor.assumeIsolated {
            guard model.libraryShown else { return }
            model.library.closed()
            withAnimation(Self.glassResize) { model.libraryShown = false }
            panel.albumsOpen = false
            log("albums: closed")
            if Self.logKeys {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    guard let self else { return }
                    log("albums: panel at \(panel.frame) after closing, glass \(model.glassFrame), \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "nothing") in front, the HUD \(panel.isKeyWindow ? "has" : "doesn't have") the keyboard", .debug)
                }
            }
            guard model.shown, panel.isKeyWindow, !panel.takesKeys, NSApp.isActive,
                  !NSApp.windows.contains(where: { $0.isVisible && $0.styleMask.contains(.titled) }),
                  let lastOtherApp, lastOtherApp != .current
            else { return }
            log("albums: the keyboard goes back to \(Self.appName(lastOtherApp))", .debug)
            // The HUD took the keyboard without bringing Muskey in front, so macOS still has that app in front, and
            // activating it again did nothing: the letters typed after Albums closed went to the HUD.
            if NSWorkspace.shared.frontmostApplication == lastOtherApp { NSApp.deactivate() } else { lastOtherApp.activate() }
        }
    }

    /// 1 to 7 show Albums, Artists, Recents, Downloads, Recordings, Hidden and Presets, and so do Tab and Shift-Tab, one after the other. ← and → step
    /// through the albums, ten at a time with Shift, Home and End go to the first and the last, and Return plays the
    /// album in front. O opens the menu of the orders, and ↑ and ↓ pick an artist in Artists. T turns the riffle's front
    /// cover over to its songs, where ↑ and ↓ move a highlight that Return plays from, and T or Escape turns it back. S switches the style
    /// between the riffle and the grid, as it switches the HUD between Wide and Card, and in the grid ↑ and ↓ step a
    /// row. In the grid of Artists the arrows move between the artists, ⌥↑ and ⌥↓ step the riffle of the picked
    /// artist's albums beside it, and Return plays the album in front. Recents takes ↑, ↓, Return and Delete, as on the
    /// back of the record. The list of Recordings, in the grid style, takes ↑, ↓ and Return, and Presets takes the arrows
    /// and Return in every style. Space, N and P play, pause
    /// and skip the song that plays, as in the rest of the HUD. Escape closes Albums, and so do ⌘W or ⌘L. Returns false
    /// for the other keys.
    private func handleAlbumsKey(_ code: Int, flags: NSEvent.ModifierFlags, inWindow: Bool = false) -> Bool {
        MainActor.assumeIsolated {
            let albums = model.library
            if flags == .command {
                // In the library window, ⌘M folds it into the mini player, and ⌘W and ⌘L close it.
                if inWindow, code == kVK_ANSI_M {
                    minimizeToMini(fromLibrary: true)
                    return true
                }
                // ⌘I: the tags of the album in front, or of the selected song of Recents.
                if code == kVK_ANSI_I {
                    editSelectedTags()
                    return true
                }
                // ⌘1 to ⌘7 pick a view as well.
                if let digit = Self.digitKeys.firstIndex(of: code), let view = albums.tabs.first(where: { $0.key == "\(digit)" }) {
                    albums.view = view
                    return true
                }
                // ⌘↩ shows the album of the song that plays. Downloads keeps ⌘↩ for Keep before it gets here.
                if code == kVK_Return || code == kVK_ANSI_KeypadEnter, inWindow {
                    guard playingFile != nil else { return false }
                    showPlayingInLibrary()
                    return true
                }
                guard code == kVK_ANSI_W || code == kVK_ANSI_L else { return false }
                inWindow ? closeLibrary(keepingHUD: code == kVK_ANSI_L) : closeAlbums()
                return true
            }
            // ⌥↑ and ⌥↓ step the column beside the grid, whose arrows move between its tiles: the upright riffle of
            // Artists, and the highlight on the songs of Albums.
            // ⌥⇧↑ and ⌥⇧↓ pick the songs that the highlight passes.
            if flags == .option || flags == [.option, .shift] {
                guard albums.layout == .grid, code == kVK_UpArrow || code == kVK_DownArrow else { return false }
                let by = code == kVK_UpArrow ? -1 : 1
                switch albums.view {
                case .artists where flags == .option: albums.step(by)
                case .artists: return false
                case .albums, .hidden: albums.stepSong(by, extend: flags.contains(.shift))
                case .recents, .downloads, .recordings, .presets: return false
                }
                return true
            }
            guard flags.isEmpty || flags == .shift else { return false }
            // A cover of the riffle turned over to its songs takes Escape, T, ↑, ↓ and Return first, and the songs beside
            // the grid of Albums take Return and Escape while one is highlighted.
            if albums.handleBackKey(code, extend: flags == .shift) { return true }
            if code == kVK_Escape {
                // A window stays open on Escape, as other windows do.
                if !inWindow { closeAlbums() }
                return true
            }
            if code == kVK_Tab {
                albums.view = albums.view.next(flags == .shift ? -1 : 1, in: albums.tabs)
                return true
            }
            if flags.isEmpty, let digit = Self.digitKeys.firstIndex(of: code), let view = albums.tabs.first(where: { $0.key == "\(digit)" }) {
                albums.view = view
                return true
            }
            if flags.isEmpty, [kVK_Space, kVK_ANSI_N, kVK_ANSI_P].contains(code) {
                if code == kVK_Space { playPause() } else { skip(code == kVK_ANSI_N ? 1 : -1) }
                return true
            }
            if flags.isEmpty, code == kVK_ANSI_J {
                toggleJump()
                return true
            }
            if albums.view == .recents {
                guard flags.isEmpty else { return false }
                // A song that plays closes Albums, as an album does.
                if !inWindow, code == kVK_Return || code == kVK_ANSI_KeypadEnter, !model.recents.isEmpty { closeAlbums() }
                return handleRecentsKey(code)
            }
            // Presets always shows as a grid.
            if albums.view == .presets { return albums.handlePresetsKey(code) }
            if code == kVK_ANSI_S, flags.isEmpty {
                albums.layout = albums.layout.other
                return true
            }
            // Recordings and hidden albums are always newest first, with no orders to pick.
            if code == kVK_ANSI_O, flags.isEmpty, albums.view != .recordings, albums.view != .hidden {
                // The frame of the order button is in the window that shows it: the library window, or the HUD.
                albums.orderMenu(under: albums.orderFrame, in: inWindow ? libraryWindow?.contentView : panel.contentView)
                return true
            }
            // T turns the riffle's front cover over to its album's songs.
            if code == kVK_ANSI_T, flags.isEmpty, albums.toggleBack() { return true }
            if albums.layout == .grid { return handleAlbumsGridKey(code, flags: flags) }
            switch code {
            case kVK_LeftArrow: albums.step(flags == .shift ? -10 : -1)
            case kVK_RightArrow: albums.step(flags == .shift ? 10 : 1)
            case kVK_UpArrow where albums.view == .artists: albums.stepArtist(flags == .shift ? -10 : -1)
            case kVK_DownArrow where albums.view == .artists: albums.stepArtist(flags == .shift ? 10 : 1)
            case kVK_Home: albums.step(-albums.shown.count)
            case kVK_End: albums.step(albums.shown.count)
            case kVK_Return, kVK_ANSI_KeypadEnter: albums.playFront()
            default: return false
            }
            return true
        }
    }

    /// The keys of the grid: ← and → step one tile, ↑ and ↓ a row, Home and End go to the first and the last. Return
    /// plays the album picked, or the album in front of the riffle beside the grid of Artists.
    private func handleAlbumsGridKey(_ code: Int, flags: NSEvent.ModifierFlags) -> Bool {
        MainActor.assumeIsolated {
            let albums = model.library
            let row = CabinetGrid.columns
            // The list of Recordings has one recording on each row.
            if albums.view == .recordings {
                switch code {
                case kVK_UpArrow: albums.gridStep(flags == .shift ? -10 : -1)
                case kVK_DownArrow: albums.gridStep(flags == .shift ? 10 : 1)
                case kVK_Home: albums.gridStep(-albums.shown.count)
                case kVK_End: albums.gridStep(albums.shown.count)
                case kVK_Return, kVK_ANSI_KeypadEnter: albums.playFront()
                default: return false
                }
                return true
            }
            if albums.view == .artists {
                switch code {
                case kVK_LeftArrow: albums.stepArtist(-1)
                case kVK_RightArrow: albums.stepArtist(1)
                case kVK_UpArrow: albums.stepArtist(-row)
                case kVK_DownArrow: albums.stepArtist(row)
                case kVK_Home: albums.stepArtist(-albums.artists.count)
                case kVK_End: albums.stepArtist(albums.artists.count)
                case kVK_Return, kVK_ANSI_KeypadEnter: albums.playFront()
                default: return false
                }
                return true
            }
            switch code {
            case kVK_LeftArrow: albums.gridStep(-1)
            case kVK_RightArrow: albums.gridStep(1)
            case kVK_UpArrow: albums.gridStep(-row)
            case kVK_DownArrow: albums.gridStep(row)
            case kVK_Home: albums.gridStep(-albums.shown.count)
            case kVK_End: albums.gridStep(albums.shown.count)
            case kVK_Return, kVK_ANSI_KeypadEnter: albums.playFront()
            default: return false
            }
            return true
        }
    }

    /// Recents in Albums: the same rows as on the back of the record, with the song that played last highlighted.
    private func showLibraryRecents() {
        if !loadRecents() { model.recents = [] }
        if !model.recents.contains(where: { $0.id == model.recentsSelection }) { model.recentsSelection = model.recents.first?.id }
        if Self.logKeys { log("albums: recents with \(model.recents.count) song\(model.recents.count == 1 ? "" : "s")", .debug) }
    }

    /// Files opened before the app finished launching, as with Open With.
    private var openedEarly: [URL]?
    private var launched = false
    /// The key that every song gets moved to when it starts playing: set while Lock Key is on, from the key that
    /// was heard when a key was picked or Lock Key was turned on.
    private var keptKey: DetectedKey? {
        didSet {
            // The button shows the lock itself, so it is never red while no key is kept, as after a relaunch.
            model.keepKey = keptKey != nil
            updateWatching(shown: model.shown)
            refreshStatus()
        }
    }
    /// The speed that every song gets when it starts playing: set while Lock Tempo is on, from the tempo that played
    /// when it was turned on, and from every change of the tempo after that.
    private var keptSpeed: Double? {
        didSet {
            model.keepTempo = keptSpeed != nil
            if keptSpeed != oldValue { refreshStatus() }
        }
    }
    /// The muted instruments and the volumes that every song gets when it starts playing: set while Lock Instruments
    /// is on, from the instruments as they played when it was turned on, and from every change of them after that.
    private var keptStems: KeptStems? {
        didSet {
            model.keepInstruments = keptStems != nil
            if keptStems != oldValue { refreshStatus() }
        }
    }
    /// The song in Muskey Player was opened by the iPhone app, which sets its key, tempo and instruments itself. The
    /// kept changes of the Mac leave it alone, so that no change applies twice.
    private var keptSkipped = false
    /// The kept instruments are being applied to a new song, which isn't a change of them.
    private var applyingKept = false
    private var shownChange: AnyCancellable?
    private var glassChange: AnyCancellable?
    private var karaokeChange: AnyCancellable?
    /// When karaoke last opened or closed.
    private var focusChangedAt = Date.distantPast
    private var glyphSheet: NSWindow?
    private var backdropChange: AnyCancellable?
    /// Blurs and dims the screen around the karaoke glass, and a click on it closes karaoke.
    private lazy var karaokeBackdrop: KaraokeBackdrops = {
        let backdrop = KaraokeBackdrops()
        backdrop.onClick = { [weak self] in
            guard let self, model.lyricsFocus else { return }
            log("click outside karaoke")
            toggleKaraoke()
        }
        return backdrop
    }()
    private var dragSettle: DispatchWorkItem?

    /// A drag can leave part of the glass off the screen. Once the mouse button is up, the panel moves it back.
    private func panelMoved(tries: Int = 0) {
        dragSettle?.cancel()
        let settle = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // Checked every 0.15 seconds while the button is down, for up to 90 seconds.
            if NSEvent.pressedMouseButtons & 1 != 0, tries < 600 { return panelMoved(tries: tries + 1) }
            if dockAfterDrag() { return }
            panel.settleAfterDrag()
            log("the HUD was dragged to a new place")
        }
        dragSettle = settle
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: settle)
    }

    /// The helper runs while the HUD is up, for the record, and for the song changes while a key is kept, while the
    /// menu bar shows a song's key, and with Always listening. It stays up when the HUD closes with a key kept, since
    /// starting it again would count the song as a new one.
    private func updateWatching(shown: Bool) {
        // While the stems or the lyrics delay play, a pause has to be heard at once, so the helper keeps telling.
        // A song that Muskey Player plays faster or slower keeps its pitch correction only while it is the one that plays.
        nowPlaying.watching = keptKey != nil || shown || songKey != nil || prefs.alwaysListen || model.stemsEngaged || lyricsDelayed
            || filePlayer.speed != 1 || songRecording != nil || slow.active || (prefs.pauseStop && changesRun)
            // The mini player and the phone's page show the song with the HUD closed.
            || prefs.miniPlayer || phoneWatches || phoneListening
    }

    /// A pitch change, a tempo change or the stems run, which the pause timeout stops.
    private var changesRun: Bool {
        pitch.running || model.shift != 0 || keptKey != nil || model.pending != nil || model.stemsEngaged || model.stemsAdjusted
            || currentSpeed != 1 || slow.active
    }

    /// Settings > General > Pause timeout: once the song has been paused that long with the HUD hidden, the pitch change,
    /// the tempo change and the stems stop, as Stop Pitch Change and the original tempo would have them. Lock Key,
    /// Lock Tempo and Lock Instruments turn off too, and nothing comes back when the song plays again.
    private var pauseStopWork: DispatchWorkItem?

    private var pauseStopWaits: Bool {
        prefs.pauseStop && !model.shown && !(nowPlaying.player?.playing ?? false) && changesRun && songRecording == nil
            && saveJob == nil && karaokeRestart == nil && !phoneListening
            // The notes window is a place where a song is paused for long, to study a bar at the tempo it was set to.
            && !notesWindow.isShown
    }

    private func syncPauseStop() {
        updateWatching(shown: model.shown)
        guard pauseStopWaits else {
            pauseStopWork?.cancel()
            pauseStopWork = nil
            return
        }
        guard pauseStopWork == nil else { return }
        let seconds = prefs.pauseStopSeconds
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            pauseStopWork = nil
            guard pauseStopWaits else { return }
            stopAfterPause(seconds)
        }
        pauseStopWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(seconds), execute: work)
    }

    private func stopAfterPause(_ seconds: Int) {
        let stopped = [
            model.shift != 0 || keptKey != nil ? String(format: "the pitch change (%+d)", model.shift) : nil,
            currentSpeed != 1 ? String(format: "the tempo change (%.0f %%)", currentSpeed * 100) : nil,
            model.stemsEngaged || model.stemsAdjusted ? "the stems" : nil,
        ].compactMap { $0 }
        log("paused for \(seconds) s with the HUD hidden, stopping \(stopped.isEmpty ? "the pitch change" : stopped.joined(separator: ", "))", .notice)
        // A slowed song's player is up to 30 seconds ahead of what was heard, so it moves back to the moment heard
        // before the slowing stops, and plays on from there. A player that is already there isn't moved.
        if slow.active, let heard = nowPlaying.track, let player = nowPlaying.player, heard.song == player.song,
           let at = heard.position(at: Date()), (player.position(at: Date()).map { $0 - at > 0.5 } ?? true) {
            slow.stop("the song was paused with the HUD hidden")
            log(String(format: "the player moves back to %.1f s, where the song was heard", at))
            movePlayer(player, to: at)
        } else {
            slow.stop("the song was paused with the HUD hidden")
        }
        if filePlayer.speed != 1 { filePlayer.setSpeed(1) }
        keptSpeed = nil
        if !model.stemVolumes.isEmpty {
            model.stemVolumes = [:]
            pitch.stemVolumes = [:]
        }
        syncSpeed()
        stopPitch()
        // The separation of the whole song into the cache stops too, and starts again the next time the stems are used.
        stemsCache.cancel()
        refreshStatus()
    }

    /// The stems play seconds behind the song, so they hold where they are while the player pauses it. A track
    /// with no title, or no track, counts as playing, so a player that doesn't report never holds the stems.
    private func syncPaused() {
        guard let track = nowPlaying.track, track.title?.isEmpty == false else { return pitch.paused = false }
        if let guess = playGuess {
            // A report from before the player took the command would undo the change that Space made.
            guard guess.playing == track.playing else { return }
            playGuess = nil
            playGuessCheck?.cancel()
        }
        // A slowed song holds at a pause, but some players (Safari) report a pause and a play within a fraction of a
        // second around a move that Muskey sent. A pause right after a move holds the output only once it lasts.
        if !track.playing, !pitch.paused, slow.movedRecently {
            if pauseDeferredUntil == nil {
                pauseDeferredUntil = Date().addingTimeInterval(0.6)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) { [weak self] in self?.syncPaused() }
            }
            if let until = pauseDeferredUntil, Date() < until { return }
        }
        pauseDeferredUntil = nil
        if pitch.paused == track.playing, Self.logKeys || pitch.stemsEngaged { log(track.playing ? "song plays" : "song paused", .debug) }
        if !track.playing {
            // A move during the pause: the stems from the cache wait for the song at its new place, from the moment it
            // plays again.
            if cachedStems, let (song, position) = pausedAt, song == track.song, let position, let now = track.position(at: Date()), abs(now - position) > 2 {
                log(String(format: "the song moved to %.1f s during the pause", now))
                pitch.cachedSeek(to: now)
                pausedAt = (song, now)
            }
            pausedAt = pausedAt ?? (track.song, track.position(at: Date()))
        } else if let (song, position) = pausedAt {
            pausedAt = nil
            // Another song, or a seek, during the pause: the held stems belong to the moment before it.
            let moved = zip([position], [track.position(at: Date())]).contains { old, new in abs((old ?? 0) - (new ?? 0)) > 2 }
            if song != track.song || moved {
                log("the song changed during the pause, the stems start over")
                pitch.restartStems()
            }
        }
        syncPauseFade()
        pitch.paused = !track.playing
    }

    /// Muskey Player fades out at a pause and back in, so the output does as well. Other players stop at once.
    private func syncPauseFade() {
        let fades = prefs.pauseFade && nowPlaying.track?.bundleID == FilePlayer.bundleID
        pitch.pauseFade = fades ? FilePlayer.pauseFade : 0
    }

    /// The song and its position when the player paused it.
    private var pausedAt: ([String?], Double?)?
    /// A pause reported right after a move, which holds the output only from this moment on.
    private var pauseDeferredUntil: Date?

    /// Space over the HUD plays or pauses the song, as the play key does. The record, the tonearm and the stems
    /// change right away, before the player reports the change, and a glyph on the record confirms it.
    private func playPause() {
        if model.phase == .idle {
            log("nothing plays: play")
            nowPlaying.play(true)
            return start()
        }
        // Muskey Player takes the command straight from Muskey and reports its clock at once, so the playhead moves
        // with the press instead of up to a second later.
        let toMuskeyPlayer = nowPlaying.track?.bundleID == FilePlayer.bundleID && filePlayer.pid != nil
        if toMuskeyPlayer { filePlayer.toggle() } else { nowPlaying.togglePlayPause() }
        guard let track = nowPlaying.track, track.title?.isEmpty == false else { return log("play or pause, with no song") }
        // A second press before the report counts from the first one.
        let playing = !(playGuess?.playing ?? track.playing)
        log("play or pause: asked \(toMuskeyPlayer ? "Muskey Player" : track.bundleID ?? "the player") to \(playing ? "play" : "pause"), "
            + "which reported the song \(track.playing ? "playing" : "paused")\(playGuess == nil ? "" : ", a press before it answered the last one")")
        playGuess = (playing, Date())
        syncPauseFade()
        pitch.paused = !playing
        showPlaying(playing, flash: true)
        syncNotesPlaying()
        // A player that ignored the command sends no change, so the guess is checked against what it reports.
        playGuessCheck?.cancel()
        let check = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if let asked = playGuess?.playing, let track = nowPlaying.track, track.playing != asked {
                log("play or pause: \(track.bundleID ?? "the player") still reports the song \(track.playing ? "playing" : "paused") 1.5 s after "
                    + "Muskey asked it to \(asked ? "play" : "pause"), so the HUD shows it \(track.playing ? "playing" : "paused")")
            }
            playGuess = nil
            syncPaused()
            syncNotesPlaying()
            if model.shown, let track = nowPlaying.track, track.title?.isEmpty == false { showPlaying(track.playing, flash: false) }
        }
        playGuessCheck = check
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: check)
    }

    /// The bars on the song that Muskey Player plays, on the back of a turned cover, move while it plays and stand still
    /// while it is paused.
    private func syncAlbumsPlaying() {
        let track = nowPlaying.track
        let plays = track?.bundleID == FilePlayer.bundleID && track?.playing == true
        // Now Playing reports on the main thread.
        MainActor.assumeIsolated {
            if model.library.playerPlays != plays { model.library.playerPlays = plays }
        }
    }

    /// What Space asked the player for, until the player reports it or 1.5 seconds pass.
    private var playGuess: (playing: Bool, at: Date)?
    private var playGuessCheck: DispatchWorkItem?
    /// When the HUD last appeared: a play or pause reported in its first moments happened while it was hidden.
    private var shownAt = Date.distantPast

    /// The record and its tonearm show the song as playing or paused, and with `flash` the glyph confirms the change.
    private func showPlaying(_ playing: Bool, flash: Bool) {
        guard model.playing != playing else { return }
        model.playing = playing
        guard flash, model.shown else { return }
        model.playFlash = PlayFlash(playing: playing, id: (model.playFlash?.id ?? 0) + 1)
        if Self.logKeys { log(playing ? "glyph play" : "glyph pause", .debug) }
    }

    /// Return while the lyrics show: karaoke, or back to the lyrics.
    private func toggleLyricsFocus() {
        guard model.lyricsShown else { return }
        karaokeAskedAt = CACurrentMediaTime()
        model.lyricsFocus.toggle()
        log(model.lyricsFocus ? "karaoke" : "lyrics at their usual size")
    }

    /// Karaoke opened from the keys, by its button or ⌘K, which closes back to the keys.
    private var karaokeFromKeys = false
    /// When the last key or click asked for karaoke, for the log of how long it took to show.
    private var karaokeAskedAt: CFTimeInterval?

    /// The karaoke button and ⌘K: karaoke from the keys or from the lyrics, and back to where it opened from.
    private func toggleKaraoke() {
        karaokeAskedAt = CACurrentMediaTime()
        if model.lyricsFocus {
            let back = karaokeFromKeys
            model.lyricsFocus = false
            log("karaoke closed")
            if back, model.lyricsShown { toggleLyrics() }
            return
        }
        let fromKeys = !model.lyricsShown
        if fromKeys {
            toggleLyrics()
            guard model.lyricsShown else { return }
        }
        model.lyricsFocus = true
        karaokeFromKeys = fromKeys
        log(fromKeys ? "karaoke from the keys" : "karaoke")
    }

    /// Karaoke mutes the vocals it finds playing, when Settings has it, and plays them again once it closes, by
    /// Return, L or the HUD closing. Vocals that were muted before, or that V changed during karaoke, stay as they are.
    private func karaokeChanged(_ on: Bool) {
        if !on {
            karaokeFromKeys = false
            model.karaokeKeys = false
            model.karaokeStems = false
            endKaraokeRestart()
        }
        // Karaoke takes the keys that change the key, which the lyrics at their usual size don't.
        updateHoverKeys()
        if on {
            if prefs.karaokeMutesVocals, model.stemsAvailable, !model.stemsMuted.contains(.vocals) {
                karaokeMutedVocals = true
                log("karaoke: vocals muted")
                setStems(model.stemsMuted.union([.vocals]), fade: true)
            }
            if prefs.karaokeRestarts { restartForKaraoke() }
            if let asked = karaokeAskedAt {
                karaokeAskedAt = nil
                log(String(format: "karaoke: set up %.0f ms after it was asked for", (CACurrentMediaTime() - asked) * 1000), .debug)
                DispatchQueue.main.async { [self] in
                    log(String(format: "karaoke: main thread free %.0f ms after it was asked for", (CACurrentMediaTime() - asked) * 1000), .debug)
                }
            }
        } else if karaokeMutedVocals {
            karaokeMutedVocals = false
            guard model.stemsMuted.contains(.vocals) else { return }
            log("karaoke: vocals play again")
            setStems(model.stemsMuted.subtracting([.vocals]), fade: true)
        }
    }

    private var karaokeMutedVocals = false

    /// Karaoke starting the song over: waiting for the model to be ready, waiting for the player to report the song at
    /// its start since the moment the move was asked for, or started over.
    /// The song moves to its start for karaoke, or to the place that a seek key asked for while the stems play:
    /// waiting for the model, waiting for the player's report of the move, and moved, with the place in seconds.
    private enum KaraokeRestart: Equatable { case waitingForModel, seeking(Date, Double), started(Double) }

    /// The move goes to the start of the song, as karaoke's, and not to the place of a seek.
    private var restartsFromStart: Bool {
        switch karaokeRestart {
        case let .seeking(_, target), let .started(target): target == 0
        case .waitingForModel: true
        case nil: false
        }
    }
    private var karaokeRestart: KaraokeRestart?
    /// Karaoke's start over steps back to the start of the song with a fade, whatever Settings > Instruments and vocals
    /// > Rewind effect has for the other steps back: a backspin all the way to the start felt like too much. Set until
    /// that one step back is heard.
    private var fadeToStart = false {
        didSet { pitch.fadeSteps = prefs.rewindEffect == .fade || fadeToStart || fadeForPhone }
    }
    /// A phone changed the instruments: the song steps back with a fade once their stems are ready, whatever the Rewind
    /// effect setting is, as the iPhone app plays it. Kept until the stems stop, so the next songs of the same change
    /// fade as well.
    private var fadeForPhone = false {
        didSet { pitch.fadeSteps = prefs.rewindEffect == .fade || fadeToStart || fadeForPhone }
    }
    private var karaokeRestartTimeout: DispatchWorkItem?

    /// Karaoke starts the song over (Settings > Lyrics > Karaoke > Start song from beginning). While the stems play, the output dips
    /// while the player moves the song to its start, and the song plays from there with its vocals while the stems of
    /// the start are separated, under the countdown. Then it rewinds to the start without them. Without the stems, the
    /// song only moves to its start.
    private func restartForKaraoke() {
        guard let track = nowPlaying.track, track.title?.isEmpty == false, track.playing else {
            return log("karaoke: no song plays, nothing to start over")
        }
        // The lyrics delay plays the song 30 seconds behind on the same timeline, with a countdown of its own.
        guard !lyricsDelayed else { return log("karaoke: the song doesn't start over while Whisper writes its lyrics") }
        guard model.stemsEngaged else {
            log("karaoke: the song starts over")
            return moveSong(track, to: 0)
        }
        // Stems that already play for this song are ready, as when karaoke opens again: it opens on them at once,
        // where the song is, with nothing to separate again.
        if pitch.stemsPlaying { return log("karaoke: the stems already play, the song goes on from where it is") }
        // Muskey Player's song starts over once the stems of its start are there, and plays on as it is until then.
        if stemsInPlayer {
            karaokeRestart = .waitingForModel
            syncStemsPlace()
            return restartInPlayer()
        }
        // The stems from the cache play at once wherever the song is, so the song moves to its start as for a seek.
        if cachedStems {
            log("karaoke: the song starts over, with the stems from the cache")
            pitch.cachedSeek(to: 0)
            return moveSong(track, to: 0)
        }
        // Core ML prepares the model for an unknown time, and the stems separated meanwhile would be wasted, so the song
        // plays on and starts over once the model is ready.
        guard StemModel.prepared else {
            log("karaoke: the song starts over once the model is ready")
            karaokeRestart = .waitingForModel
            return
        }
        beginKaraokeRestart()
    }

    private func restartInPlayer() {
        guard let track = nowPlaying.track, playerStemsReady(from: 0, seconds: 8) else { return }
        log("karaoke: the song starts over, with the stems in Muskey Player")
        endKaraokeRestart()
        moveSong(track, to: 0)
    }

    private func beginKaraokeRestart(to target: Double = 0) {
        guard let track = nowPlaying.track else { return }
        log(target == 0 ? "karaoke: the song starts over" : String(format: "seek: the stems start over at %.1f s", target))
        if target == 0, !fadeToStart { fadeToStart = true }
        let asked = Date()
        karaokeRestart = .seeking(asked, target)
        pitch.awaitingSeek = true
        // A player that ignores the move: the song plays on, and rewinds to where karaoke opened.
        let giveUp = { [weak self] in
            guard let self, case let .seeking(at, _) = karaokeRestart, at == asked else { return }
            log(restartsFromStart ? "karaoke: the player didn't move the song to its start" : "seek: the player didn't move the song", .error)
            karaokeRestart = nil
            pitch.awaitingSeek = false
            model.seekWait = nil
        }
        let filePlayer = track.bundleID == FilePlayer.bundleID
        if filePlayer {
            // Karaoke waits for the report of the move. Now Playing reports a move that it sent at once, while a seek
            // sent to Muskey Player straight would be read only a few seconds later.
            nowPlaying.seek(to: target)
        } else {
            moveSong(track, to: target) { moved in if !moved { giveUp() } }
        }
        // The Automation question can stay open for long, so the sound comes back after a while without an answer.
        let timeout = DispatchWorkItem(block: giveUp)
        karaokeRestartTimeout?.cancel()
        karaokeRestartTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + (filePlayer ? 2 : 30), execute: timeout)
    }

    /// The player reports the song at its start after karaoke moved it there: the stems start over from that moment.
    private func checkKaraokeRestart() {
        guard case let .seeking(asked, target) = karaokeRestart, let track = nowPlaying.track, track.playing,
              let position = track.position(at: Date()), position >= target - 0.5, position < target + 3,
              // A report from before the move would place the start at the wrong moment.
              (track.timestamp ?? .infinity) >= asked.timeIntervalSince1970 - 0.05 else { return }
        karaokeRestartTimeout?.cancel()
        karaokeRestart = .started(target)
        log(target == 0 ? String(format: "karaoke: the song started over %.2f s ago", position)
            : String(format: "seek: the song moved to %.1f s, %.2f s ago", target, position - target))
        // The player's timestamp can be a little early, and the start is better 50 ms late than in the moment
        // before the move.
        pitch.restartStems(back: max(0, (position - target) / max(track.rate ?? 1, 0.1) - 0.05))
        recordRewound()
    }

    private func endKaraokeRestart() {
        model.seekWait = nil
        if fadeToStart { fadeToStart = false }
        karaokeRestartTimeout?.cancel()
        karaokeRestartTimeout = nil
        karaokeRestart = nil
        pitch.awaitingSeek = false
        syncStemsPlace()
    }

    /// The seconds that the stems take to start once the model is ready: the first window, the margin after it, and
    /// about the time that a window takes to separate.
    private static var stemsWait: Double { StemModel.chunkSeconds + 0.75 + (StemModel.isInstalled(.winds) ? 1.2 : 0.6) }

    /// Karaoke counts down while the stems are separated, and says how far the song rewinds after it. Nothing shows
    /// while the player is asked to move the song to its start, which takes a moment.
    private func karaokeCountdown(_ progress: StemsProgress?) -> KaraokeCountdown? {
        guard model.lyricsFocus, let progress else { return nil }
        if case .seeking = karaokeRestart { return nil }
        // The stems in Muskey Player come in where the song is, or karaoke starts the song over with them.
        if stemsInPlayer {
            let total = Int(playerStemsWait.rounded(.up)), left = stemsWaitBegan.map { max(1, total - Int(Date().timeIntervalSince($0))) }
            return KaraokeCountdown(seconds: progress == .loading ? nil : left, total: total, restart: restartsFromStart, rewind: 0)
        }
        // The countdown starts at the seconds that the song rewinds by, rounded the same way.
        let total = Int(Self.stemsWait.rounded())
        guard case .separating = progress, let waited = pitch.stemsWaited else {
            return KaraokeCountdown(seconds: nil, total: total, restart: restartsFromStart, rewind: nil)
        }
        let left = max(1, Int((Self.stemsWait - waited).rounded()))
        // The song rewinds as far as the stems took to start: the estimate, unless they run late.
        let rewind = Int(max(Self.stemsWait, waited + 0.5).rounded())
        return KaraokeCountdown(seconds: left, total: total, restart: restartsFromStart, rewind: rewind)
    }

    /// The V key, in every layout: the vocals muted, or playing again.
    private func toggleVocals() {
        guard model.stemsAvailable else { return }
        karaokeMutedVocals = false
        let muted = model.stemsMuted.contains(.vocals) ? model.stemsMuted.subtracting([.vocals]) : model.stemsMuted.union([.vocals])
        setStems(muted, fade: true)
    }

    /// Keeps the menu bar's key on the song that plays. A song that Now Playing names for the first time starts on
    /// its remembered key, or on the turntable until a listen finds its key.
    private func syncSongKey() {
        guard let track = nowPlaying.track, track.title?.isEmpty == false else {
            // A player that quit leaves no song, and the turntable comes back. A player that starts another song
            // reports no song for a moment, so the key waits 2 seconds for a song to show up.
            if autoSong != nil { cancelAutoListen() }
            guard songKey?.song != nil, noSong == nil else { return }
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                noSong = nil
                if nowPlaying.track?.title?.isEmpty != false, songKey?.song != nil { songKey = nil }
            }
            noSong = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: item)
            return
        }
        noSong?.cancel()
        noSong = nil
        if let autoSong, autoSong != track.song || !track.playing { cancelAutoListen() }
        if songKey?.song != track.song {
            songKey = knownKey(for: track.song).map { (track.song, $0.key, true, $0.online) }
        }
        autoListenIfNeeded()
    }

    /// The key known for a song without a listen: the one that a full listen found, or else the one that Noiseblend
    /// gave before.
    private func knownKey(for song: [String?]) -> (key: DetectedKey, online: Bool)? {
        if prefs.rememberKeys, let key = keyCache.key(for: song) { return (key, false) }
        if let id = KeyCache.id(song), let heard = heardKeys[id] { return (heard.key, false) }
        if prefs.onlineKeys, let key = keyLookup.key(for: song) { return (key, true) }
        return nil
    }

    /// The key, tempo and melody range known for a song of the remote's folders, for the iPhone app.
    private func knownSong(_ song: [String?]) -> KnownSong? {
        let key = knownKey(for: song)?.key
        let tempo = knownTempo(for: song)
        let melody = keyCache.melody(for: song)
        guard key != nil || tempo != nil || melody != nil else { return nil }
        return KnownSong(key: key?.code, bpm: tempo?.bpm, bpmOnline: tempo?.online ?? false, melodyLow: melody?.low, melodyHigh: melody?.high)
    }

    /// The tempo known for a song without a listen: the one that a full listen found, or else Noiseblend's.
    private func knownTempo(for song: [String?]) -> SongTempo? {
        if prefs.rememberKeys, let bpm = keyCache.bpm(for: song) { return SongTempo(song: song, bpm: bpm) }
        if let id = KeyCache.id(song), let bpm = heardKeys[id]?.bpm { return SongTempo(song: song, bpm: bpm) }
        if prefs.onlineKeys, let bpm = keyLookup.bpm(for: song) { return SongTempo(song: song, bpm: bpm, online: true) }
        return nil
    }

    /// The pill under the key shows the tempo of the song that plays, once it is known.
    private func showTempo() {
        let song = model.track?.song
        guard model.tempo?.song != song || model.tempo == nil else { return }
        let known = scaledTempo(song.flatMap(knownTempo))
        if model.tempo != known { model.tempo = known }
    }

    /// Half or double the tempo read for a song, by `KeyCache.id`, as the phone's tempo menu chose it.
    private var bpmScales: [String: Double] {
        get { UserDefaults.standard.dictionary(forKey: "bpmScales") as? [String: Double] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "bpmScales") }
    }

    /// Half or double the tempo that was read for a song, by its title, artist and album.
    private func bpmScale(of song: [String?]) -> Double { KeyCache.id(song).flatMap { bpmScales[$0] } ?? 1 }

    /// The tempo with the half or double that was chosen for its song.
    private func scaledTempo(_ tempo: SongTempo?) -> SongTempo? {
        guard var tempo, let id = tempo.song.flatMap(KeyCache.id) else { return tempo }
        tempo.scale = bpmScales[id] ?? 1
        return tempo
    }

    /// Double time in the phone's tempo menu doubles the tempo shown for the song that plays, and half time halves it,
    /// for a tempo that was read at the wrong octave. Kept for the song, so the HUD and the phone show the same; the
    /// tempo that plays stays. Answers the tempo shown from then on, or nil without one.
    @MainActor private func remoteScaleBPM(up: Bool) -> Double? {
        guard let tempo = model.tempo else { return nil }
        let scale = tempo.scale * (up ? 2 : 0.5)
        guard (20 ... 500).contains(tempo.read * scale), let id = tempo.song.flatMap(KeyCache.id) else { return tempo.bpm }
        var scales = bpmScales
        scales[id] = scale == 1 ? nil : scale
        bpmScales = scales
        model.tempo?.scale = scale
        log(String(format: "tempo: %.1f BPM shown for the %.1f BPM that was read", tempo.read * scale, tempo.read))
        return tempo.read * scale
    }

    /// A listen heard `tempo` in `song`. Noiseblend's tempo, scaled to the level that the listen counted, makes it more
    /// exact, and the tempo is kept with the song's key.
    private func heardTempo(_ tempo: (bpm: Double, confidence: Float)?, in song: [String?]?) -> Double? {
        guard let tempo else { return nil }
        let online = prefs.onlineKeys ? song.flatMap(keyLookup.bpm) : nil
        let shown = TempoDetector.reconcile(heard: tempo.bpm, online: online)
        log(String(format: "tempo: heard %.1f BPM, confidence %.2f, Noiseblend %@, shown %.1f", tempo.bpm, tempo.confidence,
                   online.map { String(format: "%.1f", $0) } ?? "none", shown))
        if model.track?.song == song { model.tempo = scaledTempo(SongTempo(song: song, bpm: shown)) }
        return shown
    }

    /// Asks Noiseblend for the key of a song that a listen starts on. The answer shows in the menu bar unless a listen
    /// found the song's key first, and a listen in the HUD starts on it if no estimate came before it. The listen goes
    /// on either way, and its key counts over Noiseblend's.
    private func lookUpKey(_ track: NowPlaying.Track) {
        guard prefs.onlineKeys, Self.lyricsTest == nil else { return }
        let song = track.song
        keyLookup.find(track) { [weak self] key in
            guard let self, nowPlaying.track?.song == song else { return }
            showTempo()
            guard key != nil else { return }
            if songKey?.song != song, let known = knownKey(for: song) { songKey = (song, known.key, true, known.online) }
            startOnKnownKey()
        }
    }

    /// Always listening: a song that plays with no key heard yet gets a listen of the usual length, without the HUD.
    /// Its key shows in the menu bar and is remembered like the key of any listen. Each song gets two tries, for one
    /// that was paused or quiet through the first. A key from Noiseblend shows during the listen, which confirms it.
    private func autoListenIfNeeded() {
        guard micRecorder == nil, prefs.alwaysListen, state == .idle, keptKey == nil, autoTap == nil, autoAnalyzer == nil, Self.lyricsTest == nil,
              AudioCapturePermission.status == .granted, let track = nowPlaying.track, track.playing,
              track.title?.isEmpty == false, songKey.map({ $0.song != track.song || $0.online }) ?? true,
              autoTries[track.song, default: 0] < 2
        else { return }
        autoTries[track.song, default: 0] += 1
        autoSession += 1
        let current = autoSession
        autoSong = track.song
        let tap = SystemAudioTap()
        autoTap = tap
        let speed = playedSpeed
        // This listen starts at a song change with nobody waiting for it, so its tap is created in the background:
        // coreaudiod once took over 30 seconds to create one, and the main thread hung all that time (MUSKEY-7).
        tap.startInBackground(
            make: { KeyAnalyzer(sampleRate: $0, speed: speed) },
            // Only the final estimate counts here, so the ones on the way are dropped.
            onSamples: { analyzer, samples in analyzer.append(samples) { _, _ in } }
        ) { [weak self] result in
            // A cancel during the start already stopped the tap.
            guard let self, autoSession == current else { return }
            let analyzer: KeyAnalyzer
            switch result {
            case let .success(started): analyzer = started
            case let .failure(error):
                cancelAutoListen()
                return log("always listening: \(error)", .error)
            }
            autoAnalyzer = analyzer
            log("always listening to \(track.title ?? "")")
            if songKey?.song != track.song { lookUpKey(track) }
            // The listen runs its whole length. One that heard nothing ends without a key, and the song gets its second
            // try if it still plays.
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
                guard let self, autoSession == current else { return }
                finishAutoListen()
            }
        }
    }

    private func finishAutoListen() {
        guard let analyzer = autoAnalyzer, let song = autoSong else { return }
        autoTap?.stop()
        autoTap = nil
        let current = autoSession
        analyzer.finish { [weak self] result, peak, bpm in
            guard let self, autoSession == current else { return }
            autoAnalyzer = nil
            autoSong = nil
            guard peak >= 0.0005, let key = DetectedKey(result) else {
                log("always listening: no key heard")
                return autoListenIfNeeded()
            }
            guard nowPlaying.track?.song == song else { return syncSongKey() }
            log(String(format: "always listening: %@  strength %.3f", key.name, result.strength))
            autoTries[song] = nil
            let tempo = heardTempo(bpm, in: song)
            if prefs.rememberKeys { log(keyCache.store(key, strength: result.strength, bpm: tempo, for: song)) }
            if let id = KeyCache.id(song) { heardKeys[id] = (key, tempo) }
            keyLookup.heard(key, for: song)
            Task { @MainActor [weak self] in self?.model.library.keyHeard() }
            // A pitch change that runs on into this song starts from its key.
            if pitchActive, keptKey == nil { shiftBase = key }
            songKey = (song, key, true, false)
        }
    }

    /// Stops a listen of Always listening, for a listen in the HUD, a song change or a pause. It doesn't count as one
    /// of the song's tries.
    private func cancelAutoListen() {
        autoSession += 1
        autoTap?.stop()
        autoTap = nil
        autoAnalyzer = nil
        if let autoSong, let tries = autoTries[autoSong] { autoTries[autoSong] = max(0, tries - 1) }
        autoSong = nil
    }

    /// A listen in the HUD found a key for the song that it heard, or started on the song's remembered key or on
    /// Noiseblend's. A song that changed during the listen keeps the key that it has.
    private func noteKey(_ key: DetectedKey, final: Bool, online: Bool = false) {
        let song = listenSong ?? nowPlaying.track?.song
        if let playing = nowPlaying.track, playing.title?.isEmpty == false, let song, song != playing.song { return }
        if !final, let songKey, songKey.final, songKey.song == song { return }
        songKey = (song, key, final, online)
    }

    /// The record shows the song that plays. While the HUD is hidden it keeps the song that it showed last, so the
    /// HUD that opens for a song change starts on the old record and swaps to the new one.
    private func syncTrack(gapOver: Bool = false) {
        if let fake = Self.lyricsTest?.track {
            if model.track != fake { model.track = fake }
            showPlaying(fake.playing, flash: false)
            return loadLyrics()
        }
        guard nowPlaying.watching else {
            trackGap?.cancel()
            trackGap = nil
            model.track = nil
            model.artwork = nil
            showPlaying(false, flash: false)
            return
        }
        guard model.shown else {
            // The mini player follows the song while the HUD is closed: its record, its title and its turning.
            guard prefs.miniPlayer else { return }
            if model.track != nowPlaying.track { model.track = nowPlaying.track }
            if model.artwork !== nowPlaying.artwork { model.artwork = nowPlaying.artwork }
            if let track = nowPlaying.track, playGuess == nil || playGuess?.playing == track.playing { showPlaying(track.playing, flash: false) }
            return
        }
        // A player that starts another song directly (Spotify's play track, a click on a song in a list) reports no
        // song for a moment. The record holds through that gap, so the HUD swaps records instead of shrinking and
        // growing back.
        if !gapOver, nowPlaying.track?.title?.isEmpty != false, model.track?.title?.isEmpty == false {
            guard trackGap == nil else { return }
            let item = DispatchWorkItem { [weak self] in
                self?.trackGap = nil
                self?.syncTrack(gapOver: true)
            }
            trackGap = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: item)
            return
        }
        trackGap?.cancel()
        trackGap = nil
        // A play or pause of the same song, from the play key or the player, gets the glyph that Space shows. One
        // that Space asked for already shows, and a report against it is from before the player took it.
        let sameSong = model.track?.song == nowPlaying.track?.song
        if model.track != nowPlaying.track { model.track = nowPlaying.track }
        let otherPlayer = nowPlaying.track?.title?.isEmpty == false && nowPlaying.player?.bundleID != FilePlayer.bundleID
        if model.otherPlayer != otherPlayer {
            model.otherPlayer = otherPlayer
            if otherPlayer, model.queueShown || model.albumShown { closeBack() }
            updateHoverKeys()
        }
        showTempo()
        if model.artwork !== nowPlaying.artwork { model.artwork = nowPlaying.artwork }
        if let track = nowPlaying.track, playGuess == nil || playGuess?.playing == track.playing {
            showPlaying(track.playing, flash: sameSong && Date().timeIntervalSince(shownAt) > 0.6)
            syncOpeningRecord()
        }
        loadLyrics()
    }

    private var trackGap: DispatchWorkItem?
    /// The kept key, during a listen that a song change started; nil during a listen started by the hotkey.
    private var follow: DetectedKey?
    /// The first estimate of that listen has moved the song, and the key and shift hold until the listen ends.
    private var followApplied = false
    /// The key to follow was picked by a person during a listen, not kept by Lock Key: the final estimate keeps that
    /// key, and the HUD shows no red pill for it.
    private var followByPerson = false
    /// A new song plays in its original key for at least this long before Lock Key moves it.
    private static let originalKeyFor: TimeInterval = 3
    private var songChangedAt = Date.distantPast
    private let keyCache = KeyCache()
    /// The song that Now Playing named when the listen started. Its key is remembered only if it still plays at the
    /// end of the listen.
    private var listenSong: [String?]?
    /// The listen started on the key that an earlier full listen found for the song, or on Noiseblend's. Estimates
    /// don't change it, and only the final estimate can.
    private var remembered: DetectedKey?
    /// The song that this listen asked Noiseblend about, so that it asks once.
    private var lookedUp: [String?]?
    /// The keys and tempos that listens found since Muskey started, by song, also with Remember song keys off. A song
    /// that a listen found the key of shows that key at once when the HUD opens on it again.
    private var heardKeys: [String: (key: DetectedKey, bpm: Double?)] = [:]
    /// A click on the key listens to the song again, as if no key were known for it. The key that it finds replaces
    /// the remembered one.
    private var redetecting = false
    /// The HUD was opened by a person (the hotkey, the menu, a click, an opened song), or showed already when the song
    /// changed, so it stays up after the result until it is closed, unless Auto-hide is on. A HUD that a song change
    /// opened with Lock Key on closes after the period of Auto-hide either way.
    private var stayOpen = false
    private let keyLookup = KeyLookup()
    private var keyMonitor: Any?
    private var magnifyMonitor: Any?
    /// Gets keyboard focus back when the key picker closes, if a click on the HUD made Muskey the active app.
    private var lastOtherApp = NSWorkspace.shared.frontmostApplication
    private var signalSources: [DispatchSourceSignal] = []

    private let prefs = Preferences.shared
    private var prefChanges: Set<AnyCancellable> = []
    /// Made when Settings opens and let go when it closes. The pane shown is kept in `SettingsRoute`.
    private var openSettings: SettingsWindowController?
    private var settingsWindow: SettingsWindowController {
        if let openSettings { return openSettings }
        let view = SettingsView(hud: model, keyCache: keyCache, setLayout: { [weak self] card in self?.setLayout(card: card) })
        let controller = SettingsWindowController(view: view)
        controller.onClosed = { [weak self, weak controller] in
            // Settings may have opened again before this ran, and then the same window stays.
            guard let self, let controller, openSettings === controller, controller.window?.isVisible != true else { return }
            openSettings = nil
            log("settings: closed and released", .debug)
        }
        openSettings = controller
        return controller
    }

    // The estimate kept getting more accurate the longer a listen ran, and stopping early once it held steady lost
    // accuracy, so a listen has a fixed length.
    private var seconds: Double { Self.stringOption("--seconds").flatMap(Double.init) ?? Double(prefs.listenSeconds) }
    private let silenceAfter = KeyAnalyzer.firstEstimateAfter + 0.5
    /// How long a result stays up before the HUD closes, or nil when it stays up until it is closed. With Auto-hide
    /// off, only a HUD that a song change opened with Lock Key on closes by itself. `--show SECONDS` sets the period
    /// for tests.
    private var resultHideDelay: TimeInterval? {
        guard prefs.autoHide || !stayOpen else { return nil }
        return Self.stringOption("--show").flatMap(Double.init) ?? Double(prefs.autoHideSeconds)
    }

    private static func stringOption(_ name: String) -> String? { TestFlags.value(name) }

    private static func option(_ name: String, _ fallback: Double) -> Double {
        stringOption(name).flatMap(Double.init) ?? fallback
    }

    /// Muskey was opened by a person, from the Dock, Spotlight, Finder or Launchpad, and not by its login item, by the
    /// command line tool, or by `make install` (`--background`).
    /// Test scripts pass flags, and Sparkle relaunches Muskey after it installs an update: neither opens the library.
    private lazy var openedOnPurpose: Bool = {
        if UserDefaults.standard.bool(forKey: Updates.relaunchedKey) {
            UserDefaults.standard.removeObject(forKey: Updates.relaunchedKey)
            log("launch: relaunched after an update")
            return false
        }
        return !CommandLine.arguments.dropFirst().contains { $0.hasPrefix("--") }
    }()

    func applicationWillFinishLaunching(_: Notification) {
        QuietTextInput.install()
        readLaunchEvent("will finish")
    }

    /// The login item opens Muskey with an open-application event marked as a login launch. AppKit hands that event
    /// over while it finishes launching, so it is read at both steps.
    private func readLaunchEvent(_ step: String) {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return }
        let atLogin = event.eventID == kAEOpenApplication && event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        // Read in release builds too, unlike the test flags: it only keeps the library window closed.
        if atLogin { openedOnPurpose = false }
        log("launch: \(atLogin ? "a login launch" : "an open event") while it \(step) launching", .debug)
    }

    func applicationDidFinishLaunching(_: Notification) {
        readLaunchEvent("did finish")
        TagEditMac.install(.init(keyCache: keyCache, lyrics: lyricsStore, player: filePlayer, nowPlaying: nowPlaying))
        if let dir = Self.stringOption("--render") { return renderPreviews(to: dir) }
        if TestFlags.has("--log-playhead") { WaveformView.trace = { [weak self] in self?.log(String(format: "playhead %.3f", $0), .debug) } }
        if TestFlags.has("--log-notes-frames") {
            notesFrameLog = { [weak self] count, gap in self?.log(String(format: "notes frames: %d in a second, longest wait %.0f ms", count, gap * 1000), .debug) }
        }
        if let path = Self.stringOption("--render-menubar") {
            StatusItem.renderSheet(to: path)
            return NSApp.terminate(nil)
        }
        if let spec = Self.stringOption("--lyrics-lookup") { return lookUpLyrics(spec) }
        if let spec = Self.stringOption("--key-lookup") { return lookUpKeyForTesting(spec) }
        if let path = Self.stringOption("--tempo") { return tempoForTesting(path) }
        if let path = Self.stringOption("--key-file") { return keyFileForTesting(path) }
        if let dir = Self.stringOption("--dettato-check") {
            DettatoCheck.run(dir)
            return
        }
        if let path = Self.stringOption("--notes-render") {
            renderNotesWindow(fixture: path, to: Self.stringOption("--render") ?? Self.stringOption("--notes-out") ?? "/tmp")
            return NSApp.terminate(nil)
        }
        if let file = Self.stringOption("--stem-activity") {
            NotesPipeline.printActivity(file)
            return NSApp.terminate(nil)
        }
        if let path = Self.stringOption("--notes-headless") {
            NotesPipeline.headless(path)
            return
        }
        if let path = Self.stringOption("--chords") {
            // `--chords FILE` prints the beats and the chords that the lyrics would show over the file.
            Task {
                let url = URL(fileURLWithPath: path)
                let duration = await ChordDetector.duration(url)
                let started = Date()
                guard let grid = await ChordDetector.analyse(url, duration: duration) else {
                    print("chords: nothing found in \(path)")
                    exit(1)
                }
                print(String(format: "%d beats at %.1f BPM, %d chords, %.1f s for %.0f s of song", grid.beats.count, grid.bpm, grid.chords.count,
                             Date().timeIntervalSince(started), duration))
                print(grid.chords.prefix(40).map { String(format: "%.1f %@", $0.time, $0.name(moved: 0)) }.joined(separator: "  "))
                if let key = Self.stringOption("--key").flatMap(DetectedKey.init(name:)) {
                    let fitted = grid.fitted(to: key)
                    print("in \(key.name), \(fitted.count) chords:")
                    print(fitted.prefix(40).map { String(format: "%.1f %@", $0.time, $0.name(moved: 0)) }.joined(separator: "  "))
                }
                exit(0)
            }
            return
        }
        if let path = Self.stringOption("--loop-snap") {
            // `--loop-snap FILE --at S --to S` prints where presses at those moments of the file would land.
            Task {
                let at = Self.option("--at", 30), to = Self.option("--to", at + 8)
                let url = URL(fileURLWithPath: path)
                for (name, time) in [("start", at), ("end", to)] {
                    let from = max(0, time - 8)
                    let samples = await LoopSnap.excerpt(url, from: from, to: time + 1.5)
                    let started = Date()
                    let grid = LoopSnap.grid(samples, start: from)
                    let snapped = name == "start" ? LoopSnap.snap(time, grid: grid) : LoopSnap.snapEnd(time, start: LoopSnap.snap(at, grid: grid), grid: grid, bpm: nil)
                    print(String(format: "%@: pressed %.3f s, snapped %.3f s (%+.0f ms), %d beats, %d attacks, %.1f BPM, %.0f ms", name, time, snapped,
                                 (snapped - time) * 1000, grid.beats.count, grid.onsets.count, grid.bpm ?? 0, Date().timeIntervalSince(started) * 1000))
                }
                exit(0)
            }
            return
        }
        if let path = Self.waveformTest {
            Task {
                let start = Date()
                guard let waveform = await WaveformReader.read(URL(fileURLWithPath: path)) else {
                    print("waveform: can't read \(path)")
                    exit(1)
                }
                let bars = waveform.bars(40)
                print(String(format: "waveform: %.1f s, %d levels, %.0f%% heard, read in %.2f s", waveform.duration, waveform.levels.count, waveform.heard * 100, Date().timeIntervalSince(start)))
                print(bars.map { $0 < 0 ? " " : String(" ▁▂▃▄▅▆▇█".map { $0 }[min(8, Int($0 * 8.99))]) }.joined())
                exit(0)
            }
            return
        }
        if let path = Self.stringOption("--transcribe") { return TranscribeTest.run(path) }
        if TestFlags.has("--dettato-download") { return ModelDownload.dettato.downloadForTesting() }
        if let path = Self.stringOption("--dettato-install") { return ModelDownload.dettato.installForTesting(path) }
        if TestFlags.has("--sound-download") { return ModelDownload.songSound.downloadForTesting() }
        if let path = Self.stringOption("--sound-install") { return ModelDownload.songSound.installForTesting(path) }
        if let folder = TestFlags.value("--analyze-folder"), TestFlags.value("--library-tags") != nil { PresetsSelfTest.analyze(folder) }
        if TestFlags.has("--print-presets") { return MainActor.assumeIsolated { PresetsSelfTest.printLibrary() } }
        if let path = Self.stringOption("--splice-dump") {
            exit(SlowStream.searchDump(path, old: Self.option("--splice-old", 3), move: Self.option("--splice-move", 0)))
        }
        if let path = Self.stringOption("--whisper-file") { return WhisperTest.run(file: path, model: Self.stringOption("--whisper-model") ?? "") }
        if let path = Self.stringOption("--lyrics-transcribe") {
            return LyricsTranscribeTest.run(file: path, server: Self.stringOption("--whisper-server"), vocals: !TestFlags.has("--no-vocals"))
        }
        if let path = Self.stringOption("--aligner-install") { return ModelDownload.aligner.installForTesting(path) }
        if let path = Self.stringOption("--lyrics-live"), let reference = Self.stringOption("--lyrics-ref") {
            return LyricsLiveTest.run(file: path, reference: reference, plays: Self.stringOption("--plays") ?? "0-end")
        }
        if let path = Self.stringOption("--lyrics-align"), let reference = Self.stringOption("--lyrics-ref") {
            return LyricsAlignTest.run(file: path, reference: reference)
        }
        if let path = Self.stringOption("--lyrics-replay"), let server = Self.stringOption("--whisper-server") {
            return LyricsReplayTest.run(file: path, server: server, plays: Self.stringOption("--plays") ?? "0-60,0-120")
        }
        if TestFlags.has("--stems-download") { return ModelDownload.stems.downloadForTesting() }
        if TestFlags.has("--winds-download") { return ModelDownload.winds.downloadForTesting() }
        if TestFlags.has("--whisper-download") { return ModelDownload.whisper.downloadForTesting() }
        if let path = Self.stringOption("--player-stems") { return testPlayerStems(path) }
        if let path = Self.stringOption("--stems-install") { return ModelDownload.stems.installForTesting(path) }
        if let path = Self.stringOption("--winds-install") { return ModelDownload.winds.installForTesting(path) }
        if let path = Self.stringOption("--accurate-install") { return ModelDownload.accurate.installForTesting(path) }
        if let path = Self.stringOption("--accurate-stems") { return AccurateStemsTest.run(path) }
        if let folder = Self.stringOption("--accurate-dsp-check") { return AccurateDSPCheck.run(folder) }
        if let path = Self.stringOption("--stems-file") { return StemFileTest.run(path, to: Self.stringOption("--stems-out") ?? "/tmp/muskey-stems") }
        if let path = Self.stringOption("--render-song") {
            return SaveTest.run(path, to: Self.stringOption("--render-out") ?? "/tmp/muskey-render.m4a", semitones: Int(Self.option("--render-semitones", 0)),
                                speed: Self.option("--render-speed", 1),
                                mute: (Self.stringOption("--render-mute") ?? "").split(separator: ",").map { $0.lowercased() },
                                range: Self.stringOption("--render-range").flatMap { text -> ClosedRange<Double>? in
                                    let ends = text.split(separator: "-").compactMap { Double($0) }
                                    return ends.count == 2 && ends[0] < ends[1] ? ends[0] ... ends[1] : nil
                                },
                                tags: SongTags(title: Self.stringOption("--render-title"), artist: Self.stringOption("--render-artist"),
                                               cover: Self.stringOption("--render-cover").flatMap { SongTags.jpeg(NSImage(contentsOfFile: $0)) }),
                                choice: Self.stringOption("--render-format").flatMap(SaveChoice.init(argument:)))
        }

        // Error reports start before anything else of a normal launch, so a crash while Muskey sets up is reported too.
        ErrorReports.start()
        NSApp.mainMenu = mainMenu()
        hangWatch.start()
        if let seconds = Self.stringOption("--test-hang").flatMap(Double.init) {
            // Blocks the main thread on purpose, 3 s after the launch, so the log shows how a hang is written.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                self?.log(String(format: "test hang: blocking the main thread for %.1f s", seconds), .notice)
                Thread.sleep(forTimeInterval: seconds)
            }
        }
        if TestFlags.has("--show-albums") {
            // Opens Albums 3 s after the launch, for screenshots of the real glass, which renders can't draw.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.openAlbums() }
        }
        if TestFlags.has("--downloads-preview") {
            // Opens the library on Downloads 3 s after the launch, with invented songs and downloads, for screenshots of
            // the real glass, which renders can't draw.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self else { return }
                showLibrary()
                MainActor.assumeIsolated {
                    self.model.library.previewView(.downloads)
                    DownloadsList.shared.preview(rows: previewDownloadRows())
                    previewActiveDownloads()
                }
            }
        }
        if TestFlags.has("--show-shortcuts") {
            // Shows the HUD with the shortcuts 3 s after the launch, for checking their scroll in the wide layout.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self else { return }
                if !model.shown { showSources() }
                model.shortcuts = true
            }
        }
        Updates.shared.onNewVersion = { [weak self] version in
            self?.model.newVersion = version
            self?.refreshStatus()
        }
        model.onUpdate = { Updates.shared.check() }
        MainActor.assumeIsolated {
            StagedUpdate.shared.busy = { [weak self] in self?.updateHold }
            StagedUpdate.shared.willQuit = { UserDefaults.standard.set(true, forKey: Updates.relaunchedKey) }
        }
        Updates.shared.start()
        MainActor.assumeIsolated { AppStoreLink.shared.start() }
        // Keep debug logs: the time that the old Settings row kept, and the state of a daemon that ran out while Muskey
        // wasn't running.
        KeptLogsRow.migrate()
        MainActor.assumeIsolated { FeedbackKeptLogs.resume(.muskey) }
        prefs.$cacheCleanup.dropFirst().sink { [weak self] _ in DispatchQueue.main.async { self?.sweepCaches() } }.store(in: &prefChanges)
        cacheSweeper = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in self?.sweepCaches() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in self?.sweepCaches() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 90) { [weak self] in self?.checkRememberedTempos() }
        WebSync.deviceID = WebRemote.macID
        WebSync.keepListed()
        MainActor.assumeIsolated { DuplicatesModel.shared.scanAfterLaunch() }
        // Every hotkey is off while a recorder in Settings waits for a shortcut, so it can record one that another
        // hotkey of Muskey holds. That hotkey is then removed (Preferences.release), and two of them can be swapped.
        let recordingAny = prefs.$recordingHotkey.combineLatest(prefs.$recordingMicHotkey, prefs.$recordingLinkHotkey, prefs.$recordingCabinetHotkey)
            .map { $0 || $1 || $2 || $3 }.combineLatest(prefs.$recordingJumpHotkey).map { $0 || $1 }.removeDuplicates()
        prefs.$hotkey.combineLatest(recordingAny).sink { [weak self] shortcut, recording in
            self?.registerHotKey(recording ? nil : shortcut)
            self?.model.hotkeySymbols = shortcut?.symbols ?? ""
        }.store(in: &prefChanges)
        prefs.$micHotkey.combineLatest(recordingAny).sink { [weak self] shortcut, recording in
            self?.registerMicHotKey(recording ? nil : shortcut)
            self?.model.micHotkey = shortcut?.symbols ?? ""
        }.store(in: &prefChanges)
        prefs.$linkHotkey.combineLatest(recordingAny).sink { [weak self] shortcut, recording in
            self?.registerLinkHotKey(recording ? nil : shortcut)
        }.store(in: &prefChanges)
        prefs.$cabinetHotkey.combineLatest(recordingAny).sink { [weak self] shortcut, recording in
            self?.registerCabinetHotKey(recording ? nil : shortcut)
        }.store(in: &prefChanges)
        prefs.$jumpHotkey.combineLatest(recordingAny).sink { [weak self] shortcut, recording in
            self?.registerJumpHotKey(recording ? nil : shortcut)
        }.store(in: &prefChanges)
        prefs.$pauseFade.dropFirst().sink { [weak self] _ in DispatchQueue.main.async { self?.filePlayer.sendPauseFade() } }.store(in: &prefChanges)
        prefs.$launchAtLogin.sink { [weak self] in self?.updateLoginItem($0) }.store(in: &prefChanges)
        prefs.$relativeKeys.sink { [weak self] in self?.model.relativeKeys = $0 }.store(in: &prefChanges)
        prefs.$waveform.dropFirst().sink { [weak self] shown in
            self?.model.waveformShown = shown
            DispatchQueue.main.async { self?.syncWaveform() }
        }.store(in: &prefChanges)
        prefs.$waveformStyle.dropFirst().sink { [weak self] in self?.model.waveformStyle = $0 }.store(in: &prefChanges)
        prefs.$miniPlayer.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                updateWatching(shown: model.shown)
                syncMini()
            }
        }.store(in: &prefChanges)
        prefs.$miniLayout.dropFirst().sink { [weak self] layout in
            self?.mini.layout = layout
            DispatchQueue.main.async { self?.miniPanel.chooseSide() }
        }.store(in: &prefChanges)
        prefs.$miniBackground.dropFirst().sink { [weak self] background in
            self?.mini.background = background
            DispatchQueue.main.async { self?.miniPanel.chooseSide() }
        }.store(in: &prefChanges)
        prefs.$miniDirection.dropFirst().sink { [weak self] direction in
            self?.mini.songOnRecord = direction == .onRecord
            DispatchQueue.main.async { self?.miniPanel.chooseSide() }
        }.store(in: &prefChanges)
        // Published before the change, so the panel takes its new size on the next turn, once the setting reads it.
        prefs.$miniThreeFingerTap.dropFirst().sink { [weak self] _ in DispatchQueue.main.async { self?.miniPanel.syncGestures() } }.store(in: &prefChanges)
        prefs.$miniRecordScale.dropFirst().sink { [weak self] scale in
            self?.mini.recordScale = scale
            DispatchQueue.main.async { self?.miniPanel.resize() }
        }.store(in: &prefChanges)
        model.$track.dropFirst().sink { [weak self] _ in DispatchQueue.main.async { self?.syncMini() } }.store(in: &prefChanges)
        model.$lyricsShown.dropFirst().removeDuplicates().sink { [weak self] _ in DispatchQueue.main.async { self?.syncChords() } }.store(in: &prefChanges)
        mini.onHide = { [weak self] in self?.hideMiniPlayer() }
        mini.onLibrary = { [weak self] in self?.showLibrary() }
        mini.onShowHUD = { [weak self] in self?.pickKey() }
        mini.openIn = { [weak self] in self?.nowPlayingSubjects() ?? [] }
        mini.places = { [weak self] in self.map { $0.libraryPlaces($0.nowPlayingSubjects(), file: $0.playingFile) } ?? [] }
        mini.onSettings = { [weak self] in
            SettingsRoute.shared.pane = .mini
            self?.settingsWindow.show()
        }
        // The waveform of another player's song is drawn only while the HUD shows it.
        model.$shown.dropFirst().removeDuplicates().sink { [weak self] _ in DispatchQueue.main.async { self?.syncWaveform() } }.store(in: &prefChanges)
        // The library reaches down to the bottom of the HUD's glass in it, which keeps its top under the vinyl cabinet.
        model.$glassFrame.dropFirst().map { CGSize(width: $0.minY.rounded(), height: $0.height.rounded()) }.removeDuplicates()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.fitLibrary(animated: false) } }.store(in: &prefChanges)
        // The mini player hides while the HUD shows the song.
        model.$shown.dropFirst().removeDuplicates().sink { [weak self] shown in
            DispatchQueue.main.async {
                guard let self else { return }
                // The HUD that opens again unfolds the mini player.
                if shown, !self.panel.headless { self.miniFolded = nil }
                self.syncMini()
            }
        }.store(in: &prefChanges)
        prefs.$rewindEffect.sink { [weak self] effect in
            guard let self else { return }
            pitch.fadeSteps = effect == .fade || fadeToStart || fadeForPhone
        }.store(in: &prefChanges)
        // A changed timeout counts from the change.
        prefs.$pauseStop.combineLatest(prefs.$pauseStopSeconds).sink { [weak self] _ in
            DispatchQueue.main.async {
                self?.pauseStopWork?.cancel()
                self?.pauseStopWork = nil
                self?.syncPauseStop()
            }
        }.store(in: &prefChanges)
        // The menu bar menu shows the hotkeys beside their items.
        prefs.$menuBarIcon.combineLatest(prefs.$hotkey, prefs.$micHotkey, prefs.$cabinetHotkey).map { _ in () }.merge(with: prefs.$jumpHotkey.map { _ in () })
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.refreshStatus() }
            }.store(in: &prefChanges)
        // Published before the change, so the new value is read on the next turn of the run loop.
        prefs.$alwaysListen.dropFirst().removeDuplicates().sink { [weak self] on in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if !on { cancelAutoListen() }
                updateWatching(shown: model.shown)
                guard on, AudioCapturePermission.status == .undetermined else { return syncSongKey() }
                AudioCapturePermission.request { [weak self] granted in
                    if granted { self?.syncSongKey() }
                }
            }
        }.store(in: &prefChanges)
        // A key forgotten in Settings stops showing in the menu bar for the song that plays, and Always listening
        // listens to that song again. Noiseblend's key for the song is forgotten too, so the song starts over.
        keyCache.onForget = { [weak self] id in
            guard let self else { return }
            if let id { keyLookup.forget(id) } else { keyLookup.clear() }
            if let song = model.tempo?.song, id == nil || id == KeyCache.id(song) { model.tempo = nil }
            guard let song = songKey?.song, id == nil || id == KeyCache.id(song) else { return }
            songKey = nil
            autoTries[song] = nil
            autoListenIfNeeded()
        }

        model.onShift = { [weak self] shift, relative in
            if Self.logKeys { self?.log("click \(shift)\(relative ? " other mode" : "")", .debug) }
            self?.change(to: shift, relative: relative)
        }
        model.onClose = { [weak self] in self?.closeHUD() }
        model.onRedetect = { [weak self] in self?.redetect() }
        model.onStop = { [weak self] in self?.stopPitch() }
        model.onKeep = { [weak self] in self?.toggleKeep() }
        model.onKeepTempo = { [weak self] in self?.toggleKeepTempo() }
        model.onKeepInstruments = { [weak self] in self?.toggleKeepInstruments() }
        model.onLayout = { [weak self] in self?.toggleLayout() }
        model.onLyrics = { [weak self] in self?.toggleLyrics() }
        model.onChords = { [weak self] in self?.toggleChords() }
        model.onCapo = { [weak self] in self?.setCapo($0) }
        model.onSpeed = { [weak self] in self?.changeSpeed(by: $0) }
        model.onKaraoke = { [weak self] in
            if Self.logKeys { self?.log("click karaoke", .debug) }
            self?.toggleKaraoke()
        }
        model.onLyricsRetry = { [weak self] in self?.retryLyrics() }
        model.onLyricsTiming = { [weak self] in self?.pressLyricsTiming() }
        model.onLyricsTimingDismiss = { [weak self] in
            guard let self, model.lyricsTiming == .failed else { return }
            model.lyricsTiming = .unchecked
        }
        model.onLyricsNudge = { [weak self] seconds in
            guard let self else { return }
            // The arrows start from an offset that a check found and that waits to be applied.
            var base = model.lyricsShift
            if base == 0, case let .found(offset)? = model.lyricsTiming { base = offset }
            setLyricsShift(base + seconds)
        }
        model.onLyricsForget = { [weak self] in self?.forgetLyricsTiming() }
        NotificationCenter.default.addObserver(forName: LyricsStore.timingsRemoved, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.lyricsSync.forgetKept()
                self?.lyricsTimingsRemoved()
            }
        }
        NotificationCenter.default.addObserver(forName: TagEditMac.changed, object: nil, queue: .main) { [weak self] note in
            guard let done = note.object as? [TagEdit.Done] else { return }
            MainActor.assumeIsolated { self?.lyricsTimingEdited(done) }
        }
        // Songs from other apps are checked and fitted as Settings allows, and never without both models.
        lyricsSync.canFit = { [weak self] in
            guard let self else { return false }
            return AlignerModel.installed && StemModel.installed && prefs.lyricsLiveTiming && prefs.timingConditions.hold
        }
        model.onLyricsEdit = { [weak self] in self?.editLyrics() }
        model.onStem = { [weak self] stem, solo in solo ? self?.toggleStem(stem, solo: true) : self?.pressStem(stem) }
        model.onVocals = { [weak self] in self?.toggleVocals() }
        model.onStemsReset = { [weak self] in self?.playAllStems() }
        model.onStemsRetry = { [weak self] in self?.retryStems() }
        model.onSeparate = { [weak self] in self?.separate() }
        model.onCaptureSettings = { [weak self] in self?.openCaptureSettings() }
        model.onCaptureDismiss = { [weak self] in self?.dismissCaptureReminder() }
        lyricsSync.onChange = { [weak self] in self?.lyricsTimingChanged() }
        lyricsSync.whisper = { [weak self] in self?.whisperBackend() }
        lyricsSync.hearsApps = { AudioCapturePermission.granted }
        lyricsSync.onOffset = { [weak self] song, key, offset in
            // The check of a song from another app has its answer while the lyrics show: the Fix timing pill offers
            // the offset, and only a click on it moves the lines.
            guard let self, lyricsSong == song, lyricsApp != nil, let original = lyricsOriginal, LyricsFit.key(original) == key else { return }
            model.lyricsTiming = offset.map { $0 == 0 ? .onTime : .found($0) } ?? .unknown
            model.lyricsTimingKept = true
        }
        // Once Whisper writes a part of a song that it hasn't transcribed before, the song stays 30 seconds behind
        // until the lyrics are hidden or the HUD closes: a new song stops the writing while its lyrics are looked
        // up, and dropping the delay then would cut off the last 30 seconds of the song before it.
        lyricsSync.onNeedsLead = { [weak self] in self?.setLyricsDelay(true) }
        lyricsSync.onWritingFailed = { [weak self] in
            guard let self, model.lyricsWriting else { return }
            model.lyricsWriting = false
            if case let .found(lyrics) = model.lyrics, lyrics.lines.isEmpty { model.lyrics = .failed }
        }
        lyricsSync.onWritten = { [weak self] lyrics in
            guard let self, model.lyricsWriting else { return }
            // How far the written lines reach, against the position that is heard, for checking that the delay is
            // enough. Never the words.
            let position = model.track?.position(at: Date()) ?? 0
            log(String(format: "lyrics: %d lines written, the last at %.0fs, heard at %.0fs", lyrics.lines.count, lyrics.lines.last?.time ?? 0,
                       position - pitch.stemsDelay), .debug)
            model.lyrics = .found(lyrics)
            updateLyricLine()
        }
        model.onHoverChange = { [weak self] in
            // A hover that ended under a pointer that is still on the glass came from a change of the layout.
            if self?.model.hovering == false { self?.keepHover() }
            self?.dockedKeyboard()
            self?.updateHoverKeys()
            self?.updateKeysActive()
            self?.warmUpStems()
            self?.hoverFocus(moved: false)
        }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(forName: name, object: panel, queue: .main) { [weak self] _ in
                self?.updateKeysActive()
            }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            self?.keepPickerKeyboard()
        }
        statusItem.onFindKey = { [weak self] in
            if self?.state == .idle { self?.start() }
        }
        statusItem.onChangeKey = { [weak self] in self?.pickKey() }
        statusItem.onKeep = { [weak self] in self?.toggleKeep() }
        statusItem.onKeepTempo = { [weak self] in self?.toggleKeepTempo() }
        statusItem.onKeepInstruments = { [weak self] in self?.toggleKeepInstruments() }
        statusItem.onStop = { [weak self] in self?.stopPitch() }
        statusItem.onPlayAllStems = { [weak self] in self?.playAllStems() }
        statusItem.onSettings = { [weak self] in self?.settingsWindow.show() }
        statusItem.onOpenFile = { [weak self] in self?.openFile() }
        statusItem.onOpenLocation = { [weak self] in self?.openLocation() }
        statusItem.onAlbums = { [weak self] in self?.showAlbums() }
        statusItem.onRecording = { [weak self] url in
            guard let self else { return }
            log("menu: playing the recording \(url.lastPathComponent)")
            MainActor.assumeIsolated { RecordingPlays.markPlayed(url) }
            open([url])
        }
        statusItem.onAllRecordings = { [weak self] in self?.showRecordings() }
        statusItem.onJump = { [weak self] in self?.toggleJump() }
        statusItem.onMic = { [weak self] in self?.toggleMic() }
        statusItem.onShowMic = { [weak self] in self?.showMic() }
        statusItem.onCancelMic = { [weak self] in self?.cancelMic() }
        model.onMic = { [weak self] in self?.toggleMic() }
        model.onMicStop = { [weak self] in self?.stopMic() }
        model.onMicCancel = { [weak self] in self?.cancelMic() }
        model.onMicPause = { [weak self] in self?.pauseMic(self?.model.mic?.paused != true) }
        model.onMicEdit = { [weak self] in self?.editMic($0) }
        model.onRecordingEdit = { [weak self] in self?.editRecording($0) }
        filePlayer.onActivity = { [weak self] in self?.openActivity = $0 }
        MainActor.assumeIsolated {
            AlbumAdder.shared.onChange = { [weak self] in self?.albumChanged($0) }
            PlaylistSyncer.shared.start()
            LinkAdder.shared.onActivity = { [weak self] in self?.linkActivity = $0 }
            LinkAdder.shared.onChange = { ActiveDownloads.shared.refreshLinks() }
            LinkAdder.shared.showInLibrary = { [weak self] in self?.showInLibrary($0) }
            ActiveDownloads.shared.onChoice = { [weak self] id in
                guard let self, let job = AlbumAdder.shared.job(id) else { return }
                albumChanged(job)
            }
            ActiveDownloads.shared.onRetryAlbum = { [weak self] album in
                guard let self else { return }
                if albumShown?.id == album.id, case .albumFailed = albumActivity { albumActivity = nil }
                // The songs that were added are in the library now, so only the missing ones download again.
                albumChanged(AlbumAdder.shared.add(album.link, into: album.into, library: album.library, review: album.review))
            }
            ActiveDownloads.shared.onDismissAlbum = { [weak self] id in
                guard let self, albumShown?.id == id, case .albumFailed = albumActivity else { return }
                albumActivity = nil
            }
            if !TestFlags.has("--downloads-preview") { ActiveDownloads.shared.restore() }
            MusicAutoAdd.shared.start()
        }
        filePlayer.onPlaying = { [weak self] in self?.filePlays() }
        filePlayer.pauseOthers = { [weak self] done in
            guard let self else { return done() }
            nowPlaying.pauseOthers(except: FilePlayer.bundleID) { _ in done() }
        }
        activityPill.onRetry = { [weak self] in
            guard let self else { return }
            if pillShowsAccurate {
                if accurate.paused { return accurate.resume() }
                if let path = accurate.lastPath { return startAccurate(path) }
            }
            if pillShowsLink { return MainActor.assumeIsolated { LinkAdder.shared.retry() } }
            if openActivity == nil, case .saveFailed = saveActivity { return retrySave() }
            if openActivity == nil, case .recordingFailed = saveActivity {
                saveActivity = nil
                return recoverRecordings()
            }
            if openActivity == nil, saveActivity == nil, case .albumFailed = albumActivity, let job = albumShown {
                albumActivity = nil
                // The songs that failed download again into the same add, which keeps its tag sheet's rows.
                if MainActor.assumeIsolated({ AlbumAdder.shared.retry(job.id) }) { return }
                // The songs that were added are in the library now, so only the missing ones download again.
                return albumChanged(MainActor.assumeIsolated { AlbumAdder.shared.add(job.link, into: job.into, library: job.library, review: job.review) })
            }
            filePlayer.retry()
        }
        activityPill.onInstall = { [weak self] in
            guard let self else { return }
            if pillShowsLink { return MainActor.assumeIsolated { LinkAdder.shared.installDownloader() } }
            filePlayer.installDownloader()
        }
        activityPill.onSettings = { [weak self] in
            MainActor.assumeIsolated { LinkAdder.shared.dismiss() }
            SettingsRoute.shared.pane = .library
            self?.settingsWindow.show()
        }
        activityPill.onDismiss = { [weak self] in
            guard let self else { return }
            if pillShowsAccurate { return accurateActivity = nil }
            if pillShowsLink { return MainActor.assumeIsolated { LinkAdder.shared.dismiss() } }
            if openActivity != nil { return filePlayer.dismiss() }
            if saveActivity != nil { return saveActivity = nil }
            // The failure of an album leaves the Downloads view with the pill.
            if case .albumFailed = albumActivity, let id = albumShown?.id { MainActor.assumeIsolated { ActiveDownloads.shared.forget(id) } }
            albumActivity = nil
        }
        activityPill.onStop = { [weak self] activity in self?.stopDownload(activity) }
        activityPill.onDropQueue = { MainActor.assumeIsolated { LinkAdder.shared.dropQueue() } }
        activityPill.onKeep = { [weak self] in
            guard let id = self?.albumShown?.id else { return }
            MainActor.assumeIsolated { ActiveDownloads.shared.keep(id) }
        }
        activityPill.onDelete = { [weak self] in
            guard let id = self?.albumShown?.id else { return }
            MainActor.assumeIsolated { ActiveDownloads.shared.delete(id) }
        }
        model.onOpenRetry = { [weak self] in self?.filePlayer.retry() }
        model.onOpenInstall = { [weak self] in self?.filePlayer.installDownloader() }
        model.onOpenCancel = { [weak self] in self?.cancelOpening() }
        model.onOpenBackground = { [weak self] in self?.continueOpeningInBackground() }
        activityPill.onReveal = { [weak self] in
            if self?.saveActivity == nil, case .songsMoved = self?.songsActivity, let file = self?.songsShown {
                self?.songsActivity = nil
                self?.showInLibrary(file)
                return
            }
            if self?.pillShowsLink == true { return MainActor.assumeIsolated { LinkAdder.shared.reveal() } }
            if self?.saveActivity == nil, case .albumWaiting = self?.albumActivity {
                self?.albumActivity = nil
                self?.showDownloads()
                return
            }
            if self?.saveActivity == nil, case let .albumAdded(_, inDownloads, _) = self?.albumActivity, let folder = self?.albumShown?.folder {
                if inDownloads { NSWorkspace.shared.activateFileViewerSelecting([folder]) } else { self?.showInLibrary(folder) }
                self?.albumActivity = nil
                return
            }
            if self?.saveActivity == nil, case .playlistSynced = self?.albumActivity, let folder = self?.albumShown?.folder {
                self?.showInLibrary(folder)
                self?.albumActivity = nil
                return
            }
            if self?.saveActivity == nil, case let .albumKept(_, _, inDownloads) = self?.albumActivity, let folder = self?.albumShown?.folder {
                if inDownloads { NSWorkspace.shared.activateFileViewerSelecting([folder]) } else { self?.showInLibrary(folder) }
                self?.albumActivity = nil
                return
            }
            if case .recovered = self?.saveActivity, let url = self?.recoveredURL {
                self?.saveActivity = nil
                return self?.open([url]) ?? ()
            }
            guard let url = self?.savedURL else { return }
            NSWorkspace.shared.activateFileViewerSelecting([url])
            self?.saveActivity = nil
        }
        model.onSave = { [weak self] in self?.saveSong() }
        model.onSaveCancel = { [weak self] in self?.cancelSave() }
        model.onSaveStop = { [weak self] in self?.stopSave() }
        statusItem.onSave = { [weak self] in self?.saveSong() }
        model.onOpen = { [weak self] urls in self?.open(urls) }
        model.onAdd = { [weak self] urls, next in self?.add(urls, next: next) }
        model.onQueuePlay = { [weak self] id in self?.playFromQueue(id) }
        model.onQueueRemove = { [weak self] ids in self?.removeFromQueue(ids) }
        model.onQueueMove = { [weak self] ids, offset in self?.filePlayer.move(ids, to: offset) }
        model.onQueuePlayNext = { [weak self] id in self?.filePlayer.playNext(id) }
        model.onQueueToggle = { [weak self] in self?.toggleQueue() }
        model.onAlbumPlay = { [weak self] index in self?.playAlbum(from: index) }
        model.onAlbumClose = { [weak self] in self?.closeBack() }
        model.onRestart = { [weak self] in
            self?.log("start over: double click on the record")
            self?.startOver()
        }
        model.onMore = { [weak self] in self?.showMoreMenu() }
        filePlayer.onQueue = { [weak self] in self?.syncQueue() }
        filePlayer.onStarted = { [weak self] url, song in
            RecentSongs.add(url, song: song)
            SongPlays.add(url)
            // The library's Recents shows the song at the top as soon as it starts.
            guard let self, libraryWindow?.isVisible == true, model.library.view == .recents else { return }
            showLibraryRecents()
            model.recentsSelection = model.recents.first?.id
        }
        model.onRecentPlay = { [weak self] song in
            self?.log("recents: playing \(song.folder == song.url ? "a folder" : song.url.isFileURL ? "a file" : "a link")")
            self?.open([song.url])
        }
        model.onRecentAdd = { [weak self] song in self?.add([song.url], next: false) }
        model.onRecentRemove = { [weak self] song in self?.removeRecent(song) }
        model.onRecentsClear = { [weak self] in self?.clearRecents() }
        model.onListen = { [weak self] in self?.listenFromSources() }
        // A listen or a song that opens takes the HUD from the recents, which wait for the next time nothing plays.
        model.$phase.removeDuplicates().sink { [weak self] phase in
            if phase != .idle, self?.model.recentsShown == true { self?.model.recentsShown = false }
            if phase != .idle, self?.model.sources == true { self?.model.sources = false }
        }.store(in: &prefChanges)
        // Published before the change, so the keys over the HUD are read again on the next turn.
        model.$recentsShown.dropFirst().removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateHoverKeys() }
        }.store(in: &prefChanges)
        // Right after the hotkey, the HUD is the key window without the pointer over it, and the hover keys aren't
        // registered: ↑, ↓ and Return reach the recents from the panel's own key events.
        recentsKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if let self, Self.logKeys, model.recentsFlipped {
                log("recents: key \(event.keyCode) in \(event.window === panel ? "the HUD" : event.window == nil ? "no window" : "another window")", .debug)
            }
            guard let self, event.window == nil || event.window === panel, model.recentsFlipped, model.opening == nil, !model.libraryShown,
                  event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                  [kVK_UpArrow, kVK_DownArrow, kVK_Return, kVK_ANSI_KeypadEnter, kVK_Delete, kVK_ForwardDelete].contains(Int(event.keyCode))
            else { return event }
            return handleKey(Int(event.keyCode), shift: false, option: false) ? nil : event
        }
        model.onOpenFile = { [weak self] in self?.openFile() }
        model.onSeekFraction = { [weak self] in self?.seek(toFraction: $0) }
        model.onStemsClose = { [weak self] in self?.closeStems() }
        model.onOpenLocation = { [weak self] in self?.openLocation() }
        model.onAlbums = { [weak self] in self?.showAlbums() }
        model.onJump = { [weak self] in self?.toggleJump() }
        setUpAlbums()
        slow.onReturn = { [weak self] progress in self?.model.tempoReturn = progress }
        slow.onEnd = { [weak self] in self?.stopPitchIfUnwanted() }
        model.onPlayPause = { [weak self] in self?.playPause() }
        model.onSkip = { [weak self] in self?.skip($0) }
        model.onLink = { [weak self] url in self?.log("opening \(url.host() ?? url.absoluteString) in the browser") }
        filePlayer.onChange = { [weak self] in
            self?.refreshDockIcon()
            self?.syncRecording()
            self?.syncChords()
            self?.refreshStatus()
            self?.syncSpeed()
            self?.syncWaveform()
        }
        filePlayer.onCurrent = { [weak self] in
            self?.syncRecording()
            // The queue moves on before Muskey Player plays the song, so the marks of a preset's song change here.
            MainActor.assumeIsolated { self?.syncPlayingPreset() }
            // The links that the file keeps, for the ⋯ menu's Links, which shows without waiting for the file.
            if let path = self?.filePlayer.current?.path { Task.detached(priority: .utility) { _ = await SourceLinkFiles.shared.read(path) } }
        }
        filePlayer.onFade = { [weak self] in self?.pitch.dip($0) }
        connectStems()
        // Muskey Player drops its loop when it opens a file, while the same song in another file stays the same song.
        filePlayer.onReplace = { [weak self] in self?.clearLoop() }
        StemsSpeed.live = { [separating = pitch.separatingLive] in separating.value }
        CLIService.shared.stemsLive = { [separating = pitch.separatingLive] in separating.value }
        accurate.live = { [separating = pitch.separatingLive] in separating.value }
        LibraryAnalyzer.shared.stemsLive = { [separating = pitch.separatingLive] in separating.value }
        accurate.progress = { [weak self] part in
            guard let self, let job = accurate.job, job.state.active else { return }
            accurateActivity = .separating(name: job.name, progress: part, left: accurate.secondsLeft)
            refreshStatus()
        }
        accurate.onPause = { [weak self] job in
            guard let self else { return }
            accurateActivity = .separationPaused(name: job.name, progress: accurate.fraction)
            refreshStatus()
        }
        accurate.onDone = { [weak self] path, error in
            guard let self else { return }
            if error is CancellationError {
                accurateActivity = nil
            } else if error != nil {
                accurateActivity = .separationFailed(name: songName(path))
            } else {
                let instruments = StemsCache.openAccurate(for: path).map { Self.audibleStems($0).count } ?? 0
                accurateActivity = .separated(name: songName(path), instruments: instruments)
                stemsCacheLooked = nil
                syncStemsCache()
            }
            refreshStatus()
        }
        statusItem.onAccurate = { [weak self] in self?.toggleAccurate() }
        statusItem.onAccurateResume = { [weak self] in
            self?.accurate.resume()
            self?.refreshStatus()
        }
        // A separation that runs on from before Muskey quit, or that ended meanwhile.
        accurate.attach()
        statusItem.onStopPlaying = { [weak self] in self?.filePlayer.close() }
        statusItem.onAddFiles = { [weak self] in self?.addFiles() }
        statusItem.onAddLocation = { [weak self] in self?.addLocation() }
        statusItem.onMiniPlayer = { [weak self] in self?.toggleMiniPlayer() }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            // The events of a swipe that were held back from the list on the back, given back to it, go on as they are.
            if givenBack.remove(event.timestamp) != nil { return event }
            // The fingers are followed over every window, so that a swipe that starts or ends over a tooltip or
            // another window still starts and ends here.
            let step = fingers.feed(event)
            let began = TrackpadSwipe.phase(of: event) == .began
            if began { swiped = false }
            if Self.logKeys, began || step == .ended {
                log("scroll \(began ? "began" : "ended") over \(event.window === panel ? "the HUD" : event.window.map { "\(type(of: $0))" } ?? "no window")", .debug)
            }
            // A swipe that turns the record keeps its events when a tooltip opens under the pointer, or the pointer
            // leaves the HUD, so that the record finishes its turn when the fingers lift.
            guard event.window === panel || recordSwipe?.turning == true else {
                if began { recordSwipe = nil }
                return event
            }
            // Albums takes every scroll over the glass: the sleeves riffle, and nothing under them changes.
            if model.libraryShown, model.mic == nil, model.saving == nil {
                if step == .ended, recordSwipe?.turning == true { _ = turnRecord(event, step) }
                return event
            }
            // A save in progress leaves the stems and the songs as they are, and so do the shortcuts, which hide them.
            // A recording leaves the songs, the stems and the speed as they are, since they would be recorded too.
            if model.saving != nil || model.opening != nil || model.shortcuts || model.mic != nil {
                // A song that starts in the middle of a turn still lets the record finish it.
                if step == .ended, recordSwipe?.turning == true { _ = turnRecord(event, step) }
                // The shortcuts scroll in the wide layout, where they are taller than the glass.
                if model.shortcuts, model.saving == nil, model.opening == nil, model.mic == nil { return event }
                return nil
            }
            // A swipe up or down on the record turns it over to the queue or the album, and a swipe either way turns it back.
            if turnRecord(event, step) { return nil }
            // The list of the queue scrolls, and takes the sideways swipes that remove a song or play it next.
            if overQueue(event) { return event }
            // ⌘ with a scroll over the waveform zooms it, fingers up zooming in.
            if event.modifierFlags.contains(.command), overWaveform(event) {
                let sign: CGFloat = event.isDirectionInvertedFromDevice ? -1 : 1
                zoomWaveform(exp(Double(sign * event.scrollingDeltaY) * (event.hasPreciseScrollingDeltas ? 0.01 : 0.08)))
                return nil
            }
            // A scroll that begins over the time bar or the waveform while the song can't move does nothing, instead of
            // reaching the swipe that skips the song.
            if event.phase == .began || (event.phase.isEmpty && event.momentumPhase.isEmpty) {
                scrollOverStillBar = !model.seekable && overSeekPlace(event)
            }
            if scrollOverStillBar { return nil }
            return adjust(event) || swipe(step) ? nil : event
        }
        // A pinch reaches this monitor only while Muskey is the active app, since macOS sends trackpad gestures to the
        // active app alone. Muskey becomes the active app while the pointer is over the waveform (`hoverFocus`).
        magnifyMonitor = NSEvent.addLocalMonitorForEvents(matching: .magnify) { [weak self] event in
            guard let self else { return event }
            return pinch(event) ? nil : event
        }
        nowPlaying.heard = { [weak self] report in self?.slow.heard(report) ?? report }
        nowPlaying.onPlayerReport = { [weak self] in self?.slow.playerReported($0) }
        slow.player = { [weak self] in self?.nowPlaying.player }
        slow.move = { [weak self] track, seconds in self?.movePlayer(track, to: seconds) }
        slow.movesKnown = { [weak self] id in self?.seekPaths[id] != nil || Self.forcedSeekPath != nil }
        slow.refresh = { [weak self] in self?.nowPlaying.refresh() }
        slow.onReadSpeed = { [weak self] in self?.syncSpeed() }
        slow.onFailed = { [weak self] wanted in
            guard let self else { return }
            slowFailedPlayer = slowedPlayer
            model.slowFailed = wanted
        }
        model.onSlowRetry = { [weak self] in self?.retrySlowing() }
        model.onLoopSet = { [weak self] in self?.setLoopEnd($0, $1) }
        model.onNotesSelect = { [weak self] in self?.selectNotesStem($0) }
        model.onNotesStart = { [weak self] in self?.startNotes() }
        model.onNotesStartFull = { [weak self] in self?.startNotes(full: true) }
        model.onNotesPart = { [weak self] whole in self?.pickNotesPart(whole: whole) }
        model.onLoopTyping = { [weak self] in self?.loopTyping($0) }
        nowPlaying.onSongChange = { [weak self] in
            // Another song during karaoke's countdown plays as it comes.
            if self?.karaokeRestart != nil { self?.endKaraokeRestart() }
            self?.songArrives()
            self?.songChanged($0)
            self?.applyKept()
        }
        nowPlaying.onTrack = { [weak self] in
            self?.syncChords()
            self?.syncWaveform()
            self?.checkLoopSong()
            self?.listenWhenPlaying()
            self?.resumeListen()
            self?.syncPauseStop()
            self?.syncSpeed()
            self?.syncSeekable()
            self?.syncSavable()
            self?.checkRecording()
            self?.syncPaused()
            self?.syncAlbumsPlaying()
            self?.checkKaraokeRestart()
            self?.syncTrack()
            self?.startOnKnownKey()
            self?.readFileWhenNamed()
            self?.syncSongKey()
            self?.syncNotesPlaying()
        }
        // The keys over the record differ from the ones over the rest of the HUD.
        overRecordChange = model.$overRecord.removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateHoverKeys() }
        }
        // The record's gestures show in the hints once the pointer rests on it.
        recordRestChange = model.$overRecord.combineLatest(model.$overDisc).sink { [weak self] _ in
            DispatchQueue.main.async { self?.restOnRecord() }
        }
        // And over the tab of an end of the region loop, the arrows nudge that end.
        loopEndChange = model.wave.$loopEnd.map { $0 != nil }.removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateHoverKeys() }
        }
        // Over the waveform, they move the song, and the numbers go to its bars once it numbers them.
        waveHoverChange = model.wave.$hovered.removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateHoverKeys() }
        }
        barsChange = model.wave.$zoom.map { $0 > 1.05 }.removeDuplicates()
            .combineLatest(model.$loop.map { $0?.end != nil }.removeDuplicates(), model.$tempo.map { $0 != nil }.removeDuplicates())
            .sink { [weak self] _ in DispatchQueue.main.async { self?.updateHoverKeys() } }
        // A new song's listen starts with no key, and the keys that change the key come back with its first estimate.
        keyChange = model.$key.map { $0 != nil }.removeDuplicates().sink { [weak self] keyed in
            DispatchQueue.main.async {
                if keyed { self?.model.heldGlass = nil }
                self?.updateHoverKeys()
            }
        }
        // The glass that a song change held at its size lets go once the listen ends or the HUD hides.
        heldGlassChange = model.$phase.combineLatest(model.$shown).sink { [weak self] phase, shown in
            guard phase != .listening || !shown else { return }
            DispatchQueue.main.async { self?.model.heldGlass = nil }
        }
        // A save and the shortcuts leave the HUD only the keys that end them.
        lockChange = model.$saving.map { $0 != nil }.removeDuplicates().combineLatest(model.$shortcuts.removeDuplicates()).sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateHoverKeys() }
        }
        // Published before the change, so the new value comes from the publisher.
        shownChange = model.$shown.removeDuplicates().sink { [weak self] shown in
            if shown { self?.shownAt = Date() }
            // The HUD opens on the record again, not on the queue that it closed on.
            if !shown {
                DispatchQueue.main.async {
                    self?.model.queueShown = false
                    self?.model.recentsShown = false
                    self?.closeNotesPicker()
                    self?.closeAlbums()
                }
            }
            // The sink runs before `shown` changes.
            DispatchQueue.main.async { self?.syncPauseStop() }
            self?.updateWatching(shown: shown)
            self?.watchOption(shown)
            if !shown { DispatchQueue.main.async { self?.hoverFocus(moved: false) } }
            self?.updateLyricsClock(shown: shown)
            self?.updateStemMeters(shown: shown)
            self?.prepareStemModel(shown: shown)
            // With every stem playing, the song as it plays comes back once the HUD is gone.
            if !shown, self?.model.stemsAdjusted == false { self?.engageStems(false) }
            // Once the HUD has faded in, a song that changed while it was hidden swaps in on the record.
            if shown { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self?.syncTrack() } }
        }
        backdropChange = model.$lyricsFocus.combineLatest(model.$lyricsShown, model.$shown, prefs.$karaokeBackdrop)
            .map { $0 && $1 && $2 && $3 }.removeDuplicates().dropFirst().sink { [weak self] on in
                // Published before the change, so the panel is where the change leaves it on the next turn.
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    karaokeBackdrop.show(on, below: panel)
                }
            }
        // The key row and the instruments that the pointer shows in karaoke, for testing the hover from a script.
        if Self.logKeys {
            model.$karaokeKeys.removeDuplicates().dropFirst().sink { [weak self] in self?.log($0 ? "karaoke: key row shown" : "karaoke: key row hidden", .debug) }
                .store(in: &prefChanges)
            model.$karaokeStems.removeDuplicates().dropFirst().sink { [weak self] in self?.log($0 ? "karaoke: instruments shown" : "karaoke: instruments hidden", .debug) }
                .store(in: &prefChanges)
        }
        karaokeChange = model.$lyricsFocus.removeDuplicates().dropFirst().sink { [weak self] on in
            self?.focusChangedAt = Date()
            self?.karaokeLeavesLibrary(on)
            // Published before the change. The stems and the pitch change start once karaoke's first frame is drawn,
            // since they hold the main thread for a moment.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.karaokeChanged(on) }
        }
        glassChange = model.$glassFrame.removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async { self?.panel.updatePassThrough() }
            // Published before the change, so the panel reads the new frame on the next turn of the run loop.
            DispatchQueue.main.async { [weak self] in
                guard let self, panel.isVisible else { return }
                // Karaoke opens or closes in place at once, so the glass doesn't slide after it.
                panel.keepOnScreen(animated: panel.alphaValue >= 1 && Date().timeIntervalSince(focusChangedAt) > 0.6)
            }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: panel, queue: .main) { [weak self] _ in
            guard let self else { return }
            karaokeBackdrop.follow(panel)
            // Only a drag: the moves that keep the glass on the screen aren't a new place for it.
            guard NSEvent.pressedMouseButtons & 1 != 0 else { return }
            panelMoved()
        }
        pitch.onFailure = { [weak self] error in self?.pitchFailed("\(error)") }
        // A phone that listens is sent away at the old rate and connects again at the new one.
        pitch.onRate = { WebStream.shared.rate = $0 }
        pitch.stillNeeded = { [weak self] in self?.pitchWanted ?? false }
        pitch.onStemsFailure = { [weak self] error in self?.stemsFailed("\(error)") }
        stopPitchOnSignals()
        network.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async { self?.networkChanged(online: path.status == .satisfied) }
        }
        network.start(queue: .global(qos: .utility))
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app != .current else { return }
            self?.lastOtherApp = app
            // An app that comes in front over the library, as with ⌘Tab, covers the HUD in it under a pointer that
            // stays still, and the keys over the HUD turn off.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self, model.hovering, dockedHUDCovered else { return }
                log("hover ended: \(Self.appName(app)) covers the HUD in the library", .debug)
                model.hovering = false
            }
        }

        if TestFlags.has("--listen") { toggle() }
        // Test flags: start a pitch change, or open the key picker, from a sample key.
        if let shift = Self.stringOption("--shift").flatMap(Int.init) {
            shiftBase = .sample
            model.key = .sample
            setShift(shift)
        }
        // `--status-key Em` starts with the menu bar showing that key, as if a listen had found it for the song.
        if let name = Self.stringOption("--status-key") {
            guard let key = DetectedKey(name: name) else { return log("--status-key needs a key like Cm, F# or Eb", .error) }
            songKey = (nowPlaying.track?.song, key, true, false)
        }
        if let name = Self.stringOption("--keep") {
            guard let key = DetectedKey(name: name) else { return log("--keep needs a key like Cm, F# or Eb", .error) }
            keptKey = key
            log("keeping \(key.name) for the next songs")
        }
        if TestFlags.has("--pick") || Self.lyricsTest != nil {
            shiftBase = shiftBase ?? .sample
            pickKey()
        }
        // `--stems-only guitar,piano` plays only those stems, as the chips would.
        if let names = Self.stringOption("--stems-only") {
            let playing = Set(names.split(separator: ",").compactMap { name in Stem.allCases.first { $0.name.lowercased() == name.lowercased() } })
            model.stemsAvailable = StemModel.installed
            shiftBase = shiftBase ?? .sample
            model.key = model.key ?? .sample
            // As if the HUD showed the stems a few seconds before a chip was pressed: `--stems-after 0` starts cold.
            let after = Self.stringOption("--stems-after").flatMap(Double.init) ?? 3
            if after > 0 { StemModel.warmUp() }
            // `all` presses Separate instruments and vocals, which plays every stem.
            DispatchQueue.main.asyncAfter(deadline: .now() + after) { [self] in
                if names == "all" { separate() } else { setStems(Set(Stem.allCases).subtracting(playing)) }
            }
        }
        if let test = Self.lyricsTest {
            lyricsFinder.keep(test.state, for: test.track)
            syncTrack()
            toggleLyrics()
        } else if Self.lyricsPlain, model.picking {
            toggleLyrics()
        }
        recoverRecordings()
        let firstLaunch = !UserDefaults.standard.bool(forKey: "launchedBefore")
        if TestFlags.has("--settings") || firstLaunch {
            UserDefaults.standard.set(true, forKey: "launchedBefore")
            settingsWindow.show()
        }
        // Muskey opened on purpose shows the library window, with the HUD along its bottom: the key of what plays, or
        // Nothing playing with the ways to open a song. A launch at login shows only the icon in the menu bar. Muskey
        // never asks for System Audio Recording at launch: without it, the HUD offers the ways to open a song, and Live
        // system sound, which asks when pressed. The first launch shows Settings over the library.
        if openedOnPurpose || firstLaunch || TestFlags.has("--first-launch") {
            log("launch: \(openedOnPurpose ? "opened on purpose" : "the first launch"), showing the library")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self else { return }
                if libraryWindow?.isVisible != true { showLibrary() }
                if firstLaunch || TestFlags.has("--settings") { settingsWindow.show() }
            }
        }
        launched = true
        MainActor.assumeIsolated { startCLI() }
        // `--open PATH_OR_LINK` plays a file or a link, as a drop on the HUD does.
        if let text = Self.stringOption("--open"), let url = FilePlayer.url(from: text) { open([url]) }
        // `--notes-open STEM` opens the notes window on that stem of the song that `--open` plays, once it plays.
        // `--notes-fixture FILE` puts the notes of a fixture in the cache for that song first, for a Mac without them.
        if let name = Self.stringOption("--notes-open"), let stem = Stem.allCases.first(where: { $0.name.lowercased() == name.lowercased() }) {
            Task { @MainActor [weak self] in
                for _ in 0 ..< 40 {
                    try? await Task.sleep(for: .seconds(0.5))
                    guard let self else { return }
                    if playsInFilePlayer, let path = filePlayer.current?.path, let track = nowPlaying.track {
                        if let file = Self.stringOption("--notes-fixture"), let data = try? Data(contentsOf: URL(fileURLWithPath: file)),
                           let fixture = try? JSONDecoder().decode(NotesFixture.self, from: data) {
                            NotesStore.save(fixture, path: path, stem: stem)
                        }
                        return openNotes(path: path, track: track, stem: stem)
                    }
                }
                self?.log("notes: no song played for --notes-open", .notice)
            }
        }
        // `--notes-file FIXTURE` opens the notes window on the notes that `--notes-headless` wrote, without a song.
        if let path = Self.stringOption("--notes-file"), let notes = NotesModel.fixture(path) {
            wireNotes(notes)
            notesWindow.show(notes)
            syncNotesPlaying()
        }
        // `--install-yt-dlp` presses Install yt-dlp on the pill.
        if TestFlags.has("--install-yt-dlp") { filePlayer.installDownloader() }
        // `--menu "Stop Playing" [--menu-after SECONDS]` picks an item of the menu bar menu, which no automation can
        // open on macOS 27.
        // `--glyph-sheet` opens a window of live records with the play and pause glyph on their covers.
        if TestFlags.has("--glyph-sheet") {
            let paths = Self.stringOption("--glyph-covers")?.split(separator: ",").map(String.init) ?? []
            let window = NSWindow(contentViewController: NSHostingController(rootView: GlyphSheet(covers: GlyphSheet.covers(paths: paths))))
            window.title = "Glyph sheet"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            glyphSheet = window
        }
        // `--open-menu-after S` opens the menu bar menu after S seconds, so a posted key reaches the open menu.
        if let after = Self.stringOption("--open-menu-after").flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + after) { [self] in
                log("menu: opened", .debug)
                statusItem.openMenu()
            }
        }
        if let title = Self.stringOption("--menu") {
            let after = Self.stringOption("--menu-after").flatMap(Double.init) ?? 3
            DispatchQueue.main.asyncAfter(deadline: .now() + after) { [self] in
                log(statusItem.perform(title) ? "menu: \(title)" : "menu: no item \(title)", .debug)
            }
        }
        if let urls = openedEarly {
            openedEarly = nil
            open(urls)
        }
    }

    /// Open With in Finder, or a file dropped on Muskey's icon. A `muskey://` link opens one of Muskey's windows and is
    /// never played: without this, it would reach yt-dlp as a link to a song.
    func application(_: NSApplication, open urls: [URL]) {
        let links = urls.filter { $0.scheme?.lowercased() == "muskey" }
        for link in links { openLink(link) }
        let songs = urls.filter { $0.scheme?.lowercased() != "muskey" }
        guard !songs.isEmpty else { return }
        guard launched else { return openedEarly = (openedEarly ?? []) + songs }
        // A song opened from Finder plays in the library window, as a song picked there does.
        showLibrary(showHUD: false)
        open(songs)
    }

    /// `muskey://feedback[?channel=email|discord]` opens the Send feedback window, and
    /// `muskey://permissions[?highlight=<row id>]` the Permissions window. Support replies link
    /// `https://muskey.lowtechguys.com/feedback` and `/permissions`, which redirect to these.
    private func openLink(_ url: URL) {
        MainActor.assumeIsolated {
            #if DEBUG
                if FeedbackKit.handleTestSend(url, app: .muskey) { return }
            #endif
            if FeedbackKit.isFeedbackURL(url) {
                log("link: the Send feedback window")
                return MuskeyFeedback.show(channel: FeedbackKit.channel(in: url))
            }
            if PermissionsWindow.handle(url, app: .muskey) { return log("link: the Permissions window") }
            log("link: nothing opens \(url.absoluteString)", .error)
        }
    }

    /// Plays files or links: dropped on the HUD, pasted, or picked with Open File… and Open URL…, or sent by the tool
    /// or the phone (`fromMac` false). `start` is the song of `urls` that plays first, for files that are no folders,
    /// like the songs of an album. With `follows`, the library's riffle moves to the album of the song that plays first,
    /// while the library shows.
    private func open(_ urls: [URL], fromMac: Bool = true, start: Int = 0, follows: Bool = true) {
        if fromMac { revealHeadless() }
        withFolders(urls) { [self] urls, folders in
            log("opening \(urls.count == 1 ? (urls[0].isFileURL ? "a file" : "a link") : "\(urls.count) items")\(folders.isEmpty ? "" : " from \(Set(folders.values).count == 1 ? "a folder" : "\(Set(folders.values).count) folders")")")
            // A song that a person opens shows, also over one that keeps opening in the background.
            openingInBackground = false
            raisesHUD = true
            openedByPerson = true
            keptSkipped = false
            // Another list can have songs of the preset that played, and `playPreset` sets it again after this.
            playingPreset = nil
            filePlayer.open(urls, folders: folders, start: folders.isEmpty ? start : 0)
            raisesHUD = false
            // A song played from Recents, Jump to, the phone, the tool or a drop moves the riffle to its album, as a click
            // on its sleeve does. A song that the queue moves on to leaves the riffle where the person left it.
            let first = folders.isEmpty && urls.indices.contains(start) ? urls[start] : urls.first
            if follows, let first, first.isFileURL, libraryWindow?.isVisible == true {
                MainActor.assumeIsolated { model.library.follow(first) }
            }
        }
    }

    // MARK: Presets

    /// How the songs of the library sound: Analyze measures them, and the presets and the smart shuffle read it.
    @MainActor private func startAnalyzer() {
        let analyzer = LibraryAnalyzer.shared
        analyzer.newSongs = prefs.analyzeNewSongs
        analyzer.known = { songs in await MainActor.run { WebRemote.shared.known(songs) } }
        analyzer.onMeasured = { LibraryPresets.shared.refresh() }
        AlbumMarks.onHidden = { LibraryPresets.shared.refresh() }
        analyzer.start()
        LibraryPresets.shared.refresh()
    }

    /// The preset whose songs Muskey Player plays, with the files of its queue.
    private var playingPreset: (id: String, files: Set<String>)?

    /// Plays a new queue of songs that match the preset, which follows the song at the path `after` when given. Gives a reason
    /// when it can't.
    @MainActor @discardableResult
    func playPreset(_ id: String, after: String? = nil) -> String? {
        let presets = LibraryPresets.shared
        guard let preset = presets.list[id], preset.removed != true else { return "That blend was deleted" }
        guard model.mic == nil, model.saving == nil else { return "Muskey is recording" }
        let songs = presets.queue(of: preset, recent: RecentSongs.load().map(\.url.path), after: after, oneKey: keptKey != nil)
        guard !songs.isEmpty else { return presets.library == nil ? "Analyze the library first" : "No songs match" }
        log("presets: playing \(songs.count) songs of a preset")
        open(songs.map { URL(fileURLWithPath: $0) }, follows: false)
        playingPreset = (id, Set(songs))
        syncPlayingPreset()
        return nil
    }

    /// The preset that plays now: nil once another list was opened or the preset was deleted.
    @MainActor var presetNow: String? { playsInFilePlayer ? loadedPreset : nil }

    /// The preset of the song that Muskey Player has, playing or paused.
    @MainActor private var loadedPreset: String? {
        guard let playingPreset, let file = filePlayer.current?.path, playingPreset.files.contains(file),
              LibraryPresets.shared.list[playingPreset.id]?.removed != true else { return nil }
        return playingPreset.id
    }

    @MainActor private func syncPlayingPreset() {
        let loaded = loadedPreset
        if model.library.playingPreset != loaded { model.library.playingPreset = loaded }
        let judged = judgedSong
        guard judged?.kind != model.blendVerdict?.kind || (judged == nil) != (model.blendVerdict == nil) else { return }
        model.blendVerdict = judged.map { BlendVerdict(kind: $0.kind) { [weak self] in _ = self?.judge($0) } }
        updateHoverKeys()
    }

    // MARK: Like and Dislike

    /// The song that plays in a preset, as an example of it, and what was said about it there.
    @MainActor private var judgedSong: (preset: String, song: SongPreset.Example, kind: SongPreset.Verdict.Kind?)? {
        let presets = LibraryPresets.shared
        guard let id = presetNow, let path = filePlayer.current?.path, let song = presets.example(path) else { return nil }
        return (id, song, presets.list[id]?.verdict(on: song.sound))
    }

    /// Likes or dislikes the song that plays in its preset, or takes that back when it was said before. A disliked song is
    /// excluded from the preset: the next one plays, and the rest of the queue is made again without what sounds like it.
    /// Gives a reason when nothing can be said.
    @MainActor @discardableResult
    func judge(_ kind: SongPreset.Verdict.Kind) -> String? {
        guard let judged = judgedSong, let path = filePlayer.current?.path else { return "No blend is playing" }
        // A quick second press would take the exclusion back while the next song starts, or exclude that one too.
        if let excludedAt, Date().timeIntervalSince(excludedAt) < 1 { return nil }
        let presets = LibraryPresets.shared, back = judged.kind == kind
        presets.change { $0.judge(judged.song, back ? nil : kind, in: judged.preset) }
        log("presets: \(back ? "took back " : "")\(kind == .liked ? "a like" : "a dislike") of the song that plays")
        guard kind == .excluded, !back, let preset = presets.list[judged.preset] else {
            syncPlayingPreset()
            return nil
        }
        excludedAt = Date()
        let own = playingPreset?.files ?? [], place = filePlayer.queue.firstIndex { $0.id == filePlayer.currentID } ?? 0
        let played = Set(filePlayer.queue.prefix(place + 1).map(\.url.path))
        let songs = presets.queue(of: preset, recent: RecentSongs.load().map(\.url.path), after: path, without: played, oneKey: keptKey != nil)
        // Songs that somebody put in the queue themselves stay in it.
        if !songs.isEmpty { filePlayer.follow(with: songs.map { URL(fileURLWithPath: $0) }) { !own.contains($0.url.path) } }
        playingPreset = (judged.preset, own.union(songs))
        if filePlayer.hasNext { filePlayer.skip(1) }
        syncPlayingPreset()
        return nil
    }

    /// When Dislike last went on to another song.
    private var excludedAt: Date?

    @MainActor @objc private func likeFromMenu() { judge(.liked) }
    @MainActor @objc private func dislikeFromMenu() { judge(.excluded) }

    // MARK: Command line

    /// The `muskey` tool reaches the app through `CLIService`, which plays its songs here.
    @MainActor private func startCLI() {
        // A Muskey that crashed or was killed while a phone listened left the output muted.
        if OutputMute.leftMuted {
            OutputMute.set(false)
            log("remote: the sound output that the last run left muted is unmuted")
        }
        let cli = CLIService.shared
        cli.play = { [weak self] request, job in self?.cliPlay(request, job: job) }
        cli.knownKey = { [weak self] song in self?.knownKey(for: song)?.key }
        cli.serve = { WebLinks.shared.serve($0) }
        WebLinks.shared.startIfNeeded()
        WebRemote.shared.recents = { [weak self] in await self?.remoteRecents() ?? [] }
        WebRemote.shared.state = { [weak self] in self?.remoteState() }
        WebRemote.shared.nowCover = { [weak self] in self?.model.artwork }
        WebRemote.shared.mute = { [weak self] in self?.setOutputMuted($0) }
        WebRemote.shared.transport = { [weak self] in self?.remoteTransport($0) }
        WebRemote.shared.songShown = { [weak self] in self?.remoteSongShown() }
        WebRemote.shared.loop = { [weak self] in self?.remoteLoop($0) }
        WebRemote.shared.shuffle = { [weak self] in self?.remoteShuffle() }
        WebRemote.shared.playPreset = { [weak self] id in self.map { $0.playPreset(id) } ?? "Muskey is closing" }
        WebRemote.shared.judge = { [weak self] kind in self.map { $0.judge(kind) } ?? "Muskey is closing" }
        WebRemote.shared.mic = { [weak self] in self?.remoteMic($0) }
        WebRemote.shared.volume = { [weak self] stem, volume in self?.setStemVolume(stem, (volume * 100).rounded() / 100) }
        WebRemote.shared.phoneStems = { [weak self] in self?.fadeForPhone = true }
        WebRemote.shared.scaleBPM = { [weak self] in self?.remoteScaleBPM(up: $0) }
        WebRemote.shared.playingFile = { [weak self] in self.flatMap { $0.playsInFilePlayer ? $0.filePlayer.current?.path : nil } }
        WebRemote.shared.waveform = { [weak self] in self?.model.wave.waveform }
        WebRemote.shared.fileWaveform = { [weak self] in await self?.remoteFileWaveform() }
        WebRemote.shared.waveLanes = { [weak self] in self?.remoteLanes($0) ?? [] }
        WebRemote.shared.known = { [weak self] songs in songs.map { self?.knownSong($0) } }
        startAnalyzer()
        WebRemote.shared.storeMelody = { [weak self] song, low, high, key in
            guard let self, prefs.rememberKeys else { return }
            log("library: \(keyCache.storeMelody(low: low, high: high, for: song, key: key))")
        }
        // Save Song, for the card of the Mac's long operations on the web remote's home view.
        WebRemote.shared.saving = { [weak self] in
            switch self?.saveActivity {
            case let .saving(name, progress)?: (name, progress, nil)
            case let .recording(name, left, progress)?: (name, progress, left)
            default: nil
            }
        }
        WebRemote.shared.cancelSave = { [weak self] in self?.cancelSave() }
        WebStream.shared.onListening = { [weak self] on in self?.phoneListens(on) }
        pitch.stream = WebStream.shared.ring
        WebRemote.shared.update()
        cli.start()
    }

    /// The changes for the song that plays now which still wait for the HUD and the key.
    private var liveWait: (request: CLIRequest, job: CLIJob)?

    /// Plays the inputs of the tool in the HUD, or listens to the song that plays now, and applies the changes once
    /// the song plays and its key is known: the key, the speed, the region loop, the stems and the notes window.
    @MainActor private func cliPlay(_ request: CLIRequest, job: CLIJob) {
        // Lock Key, Lock Tempo and Lock Instruments change at once: they are for the next songs, which need no listen.
        if request.changesKeeps {
            if let error = setKeeps(key: request.keepKey, tempo: request.keepTempo, instruments: request.keepInstruments) { return job.fail(error) }
            if request.onlyKeeps { return job.finish(keptMessage) }
        }
        // A song that plays while the microphone records would be recorded too, and the HUD shows the recording.
        if micRecorder != nil { return job.fail("the Mac is recording. Stop the recording first") }
        // From the phone with Settings > Remote > Hide HUD for phone actions on: the HUD runs without its window until the job ends,
        // unless it was already up on the Mac.
        if request.headless == true, state == .idle || panel.headless {
            if !panel.headless { log("the HUD runs hidden for the phone") }
            panel.headless = true
            headlessJobs += 1
            job.onEnd = { [weak self] in self?.endHeadlessJob() }
        }
        if request.inputs.count == 1, let uri = Spotify.uri(from: request.inputs[0]) { return cliSpotify(uri, request: request, job: job) }
        if request.inputs.contains(where: Spotify.isLink) { return job.fail("that Spotify link names no song, album or playlist") }
        let urls = request.inputs.compactMap(FilePlayer.url(from:))
        guard urls.count == request.inputs.count else { return job.fail("Muskey can't open \(request.inputs.first ?? "the input")") }
        if (request.stems != nil || request.mute != nil || request.notes != nil), !StemModel.installed {
            return job.fail("the separation model is not installed. Install it in Settings > Instruments and vocals")
        }
        let ready = { [weak self] () -> Bool in
            guard let self else { return false }
            return model.pending == nil && model.key != nil && state == .showing
        }
        if urls.isEmpty {
            guard request.notes == nil else {
                return job.fail("--notes needs a song file or a link. For the song that plays now, press T over the HUD")
            }
            if state == .idle { toggle() }
            // A pitch change that only corrects a tempo has no key to open the HUD on, so the HUD listens for one.
            if state == .idle { start() }
            job.step = "Listening"
            // Changes sent while an earlier one still waits for the HUD or the key are applied as one, the newest
            // value of each winning. Waiting side by side, they would apply in the order that their waits end.
            var request = request
            if let waiting = liveWait, !waiting.job.done {
                request = waiting.request.followed(by: request)
                waiting.job.finish()
            }
            liveWait = (request, job)
            // The tempo, the instruments and a loop need no key, so a song whose key isn't found still takes them
            // once the listen ends.
            let listened = { [weak self] () -> Bool in
                guard let self else { return false }
                return model.pending == nil && state != .idle && (model.key != nil || model.phase != .listening)
            }
            let changes = request
            return cliWait(job, seconds: 90, until: request.key == nil ? listened : ready) { [weak self] in
                guard let self else { return }
                if liveWait?.job === job { liveWait = nil }
                cliApply(changes, job: job)
            }
        }
        let before = filePlayer.current?.path
        let songBefore = nowPlaying.track?.song
        let opened = Date()
        // A failure that the HUD showed before this song opened isn't this song's failure.
        let staleActivity = openActivity
        var fresh = false
        open(urls, fromMac: false)
        // The iPhone app moves the song to its own kept key, tempo and instruments.
        keptSkipped = request.ownChanges == true
        if let link = urls.first(where: { !$0.isFileURL }), !LinkDownload.directExtensions.contains(link.pathExtension.lowercased()), Downloader.find() == nil {
            return job.fail("links of this site need yt-dlp. Click Install yt-dlp in Muskey's HUD on the Mac")
        }
        job.step = urls[0].isFileURL ? "Opening" : "Downloading"
        // The ✕ of the phone stops the download of the link, which takes back what it wrote.
        if urls.contains(where: { !$0.isFileURL }) {
            job.onCancel = { [weak self, weak job] in
                // A job that ended leaves the song that opens next alone.
                guard let self, job?.done == false, OpeningState(openActivity)?.failed == false else { return }
                log("the phone stopped the song that opens")
                cancelOpening()
            }
        }
        // Muskey Player names the new song once it plays it. The same file opened again plays as the song that was there.
        cliWait(job, seconds: urls[0].isFileURL ? 60 : 900, until: { [weak self] in
            guard let self else { return false }
            // A link that downloads keeps the song that played before it in Muskey Player until the download ends.
            if openActivity != staleActivity { fresh = true }
            switch openActivity {
            case let .opening(step, _, _, progress):
                fresh = true
                job.step = switch step {
                case .reading: "Reading the link"
                case .downloading: "Downloading"
                case .converting: "Converting"
                case .updating: "Updating yt-dlp"
                }
                job.progress = progress
                return false
            case .installing:
                fresh = true
                job.step = "Installing yt-dlp"
                return false
            case .failed where fresh:
                job.fail("the link couldn't be downloaded")
                return false
            case .installFailed where fresh:
                job.fail("yt-dlp couldn't be installed")
                return false
            case .unplayable where fresh:
                job.fail("Muskey can't play that file")
                return false
            default: break
            }
            guard playsInFilePlayer, let path = filePlayer.current?.path else { return false }
            if job.step != "Reading the key", path != before || Date().timeIntervalSince(opened) > 3 { job.step = "Reading the key" }
            // Now Playing names the new song a moment after Muskey Player starts it, and reports it as a song change a
            // second later, which makes the HUD listen to it. Until then the HUD can show the key of the song that
            // played before. A file named like the song before it is taken as that song after 3 seconds.
            let song = nowPlaying.track?.song
            let named = path == before || (song != songBefore ? nowPlaying.reported == song : Date().timeIntervalSince(opened) > 3)
            return (path != before || Date().timeIntervalSince(opened) > 3) && named && ready()
        }) { [weak self] in self?.cliApply(request, job: job) }
    }

    /// Plays a Spotify link in Spotify, then listens to it once Spotify plays the new song, as the hotkey does, and
    /// applies the changes. Sent from away from the Mac, the song plays with the Mac's sound output muted.
    @MainActor private func cliSpotify(_ uri: String, request: CLIRequest, job: CLIJob) {
        guard request.notes == nil else {
            return job.fail("--notes needs a song file or a link. For a song from Spotify, press T over the HUD")
        }
        if (request.stems != nil || request.mute != nil), !StemModel.installed {
            return job.fail("the separation model is not installed. Install it in Settings > Instruments and vocals")
        }
        let unmuted = request.remote && !muteForRemote()
        let before = nowPlaying.track
        let sent = Date()
        job.step = "Opening Spotify"
        log("cli: playing \(uri.split(separator: ":").dropLast().joined(separator: ":")) in Spotify")
        Spotify.play(uri) { [weak self] outcome in
            guard let self else { return }
            // Nothing plays after a failure, so the sound that the remote muted comes back.
            switch outcome {
            case .refused:
                restoreRemoteMute()
                return job.fail("Muskey isn't allowed to control Spotify. Allow it in System Settings > Privacy & Security > Automation")
            case .needsConsent:
                restoreRemoteMute()
                return job.fail("Muskey needs permission to control Spotify. Click Allow in the dialog on the Mac, then send the link again")
            case let .failed(reason):
                restoreRemoteMute()
                return job.fail(reason)
            case .playing: break
            }
            job.step = "Listening"
            cliWait(job, seconds: 60, until: { [weak self] in
                guard let self, let track = nowPlaying.track, track.bundleID == Spotify.bundleID, track.playing else { return false }
                // The song that Spotify played before is still reported for a moment after the new one starts.
                let changed = before?.bundleID != Spotify.bundleID || track.song != before?.song || Date().timeIntervalSince(sent) > 4
                guard changed else { return false }
                if state == .idle { toggle() }
                return model.pending == nil && model.key != nil && state == .showing && model.track?.song == track.song
            }) { [weak self] in self?.cliApply(request, job: job, notes: unmuted ? ["the Mac's sound couldn't be muted"] : []) }
        }
    }

    /// Whether the sound output was muted before Muskey muted it for the remote, while Muskey's mute lasts. The switch
    /// on the remote and the hotkey end it, and the HUD closing doesn't, since nobody may be at the Mac to hear it.
    private var remoteMuteBefore: Bool?

    /// Mutes the sound output, and tells whether it is muted now.
    @discardableResult private func muteForRemote() -> Bool {
        guard remoteMuteBefore == nil else { return true }
        guard let before = OutputMute.muted else {
            log("remote: the sound output has no mute or volume, the pitch change sends it silence")
            return false
        }
        guard before || OutputMute.set(true) else {
            log("remote: the sound output can't be muted, the pitch change sends it silence", .error)
            return false
        }
        remoteMuteBefore = before
        // Kept for a Muskey that crashes or is killed while the output is muted: the next launch unmutes it.
        if !before { OutputMute.leftMuted = true }
        log("remote: sound output muted")
        return true
    }

    private func restoreRemoteMute() {
        guard let before = remoteMuteBefore else { return }
        remoteMuteBefore = nil
        if !before, OutputMute.stillMuted || OutputMute.muted == true {
            OutputMute.set(false)
            log("remote: sound output unmuted")
        }
    }

    /// The Mac's sound output from the remote's switch.
    private func setOutputMuted(_ muted: Bool) {
        if muted {
            muteForRemote()
        } else {
            remoteMuteBefore = nil
            OutputMute.set(false)
        }
    }

    /// The player's position each time that it was reported anew, by the moment that it starts from. While the stems
    /// play seconds behind the player, the moment that is heard is where the song was that many seconds ago, which after
    /// a skip or a seek is still the place before it. 40 seconds cover the 30 of the lyrics delay.
    private var positionHistory: [(at: Double, track: NowPlaying.Track)] = []

    private func notePosition(_ track: NowPlaying.Track?) {
        guard let track, track.elapsed != nil else { return }
        if let last = positionHistory.last?.track, last.song == track.song, last.elapsed == track.elapsed, last.timestamp == track.timestamp,
           last.rate == track.rate { return }
        let now = Date().timeIntervalSince1970
        positionHistory.append((track.timestamp ?? now, track))
        if let old = positionHistory.lastIndex(where: { $0.at < now - 40 }), old > 0 { positionHistory.removeFirst(old) }
    }

    /// The moment of `track` that is heard now: where it was `pitch.stemsDelay` seconds ago.
    private func heardPosition(_ track: NowPlaying.Track?) -> Double? {
        guard let track, let now = track.position(at: Date()) else { return nil }
        // Only the player's own reports go in the history, not the HUD's copy of the song.
        notePosition(nowPlaying.track)
        let delay = pitch.stemsDelay
        guard delay > 0.05 else { return now }
        let then = Date(timeIntervalSinceNow: -delay)
        guard let past = positionHistory.last(where: { $0.at <= then.timeIntervalSince1970 && $0.track.song == track.song })?.track,
              let position = past.position(at: then)
        else { return max(0, now - delay) }
        return position
    }

    /// The progress of the separation of the song that plays, for the phone's Vocals button: 0 while the model loads.
    @MainActor private func remoteSeparating() -> Double? {
        guard !model.stemsFailed, let progress = model.stemsProgress else { return nil }
        return switch progress {
        case .loading: 0
        case let .separating(fraction): fraction
        }
    }

    /// What the web remote shows of the HUD: the song that plays, its key and the change, and the Mac's sound output.
    @MainActor private func remoteState() -> WebRemote.State {
        phonePolled()
        // The HUD's record keeps the song that it showed last while it is hidden, so the phone reads the player then.
        let track = model.shown ? model.track ?? nowPlaying.track : nowPlaying.track
        let app = track?.bundleID.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first?.localizedName }
        // A play, a pause or a seek that the player hasn't reported yet, as the HUD shows it.
        let playing = remotePlaying(track) ?? false
        let seeked = seekTarget.flatMap { target in
            track.flatMap { target.song == $0.song && Date().timeIntervalSince(target.at) < 2 ? target.seconds + (playing ? Date().timeIntervalSince(target.at) : 0) : nil }
        }
        return WebRemote.State(
            title: track?.title, artist: track?.artist, app: playsInFilePlayer ? "Muskey Player" : app, playing: playing,
            listening: state != .idle && model.phase == .listening, key: remoteKey(track)?.code, shift: model.shift, relative: model.relative,
            bpm: model.tempo?.bpm, speed: currentSpeed, cover: model.artwork != nil, muted: OutputMute.muted,
            relativeKeys: prefs.relativeKeys, file: playsInFilePlayer ? filePlayer.current?.path : nil,
            // While the stems play seconds behind the player, the phone shows the moment that is heard, as the lyrics do,
            // and a seek is heard only that much later.
            position: (pitch.stemsDelay < 0.5 ? seeked : nil) ?? heardPosition(track), duration: track?.duration,
            seekable: model.seekable, mac: Self.macName,
            // Only the stems that the HUD shows: a finer stem of the accurate separation can wait muted for its stems.
            mutedStems: model.stemsMuted.filter { Stem.shown.contains($0) }.map { $0.name.lowercased() }.sorted(),
            stemVolumes: Dictionary(uniqueKeysWithValues: model.stemVolumes.filter { Stem.shown.contains($0.key) }.map { ($0.key.name.lowercased(), $0.value) }),
            stems: Stem.playingAccurate?.map { $0.name.lowercased() },
            separating: remoteSeparating(),
            hasNext: playsInFilePlayer ? filePlayer.hasNext : nil, hasPrevious: playsInFilePlayer ? filePlayer.hasPrevious : nil,
            recordingDenied: phoneDeaf ? true : nil,
            loop: model.loop.map { WebRemote.State.Loop(start: $0.start, end: $0.end) },
            mic: remoteMicState(), recording: remoteRecordingState(),
            wave: remoteWaveVersion(),
            source: remoteSource(track).kind, sourceApp: remoteSource(track).app,
            rewinds: remoteRewinds, rewindAgo: remoteRewinds > 0 ? Date().timeIntervalSince(remoteRewoundAt) : nil,
            rewindSoon: playing && ((model.stemsProgress != nil && !stemsInPlayer) || model.lyricsWaiting != nil || karaokeRestart == .waitingForModel || {
                if case .seeking = karaokeRestart { return true }
                return false
            }()),
            keepKey: keptKey != nil, keepTempo: keptSpeed != nil, keepInstruments: keptStems != nil,
            album: track?.album, preset: presetNow, judges: model.blendVerdict == nil ? nil : true, verdict: model.blendVerdict?.kind?.rawValue
        )
    }

    /// Record, Stop, Cancel and the changes of a recording from the phone. Answers why the Mac did nothing, or nil.
    @MainActor private func remoteMic(_ action: WebMic) -> String? {
        switch action.action {
        case "start":
            if micRecorder != nil { return model.mic?.phone == true ? "A phone already records on the Mac" : "The Mac already records" }
            if action.source == "phone", let rate = action.rate {
                log("remote: recording from the microphone of \(action.deviceName) at \(Int(rate)) Hz")
                startMic(phone: (rate, action.deviceName), headless: WebRemote.headless == true)
                WebRemote.phoneToken.withLock { $0 = action.token }
                return nil
            }
            if Self.stringOption("--mic-file") == nil {
                switch AVCaptureDevice.authorizationStatus(for: .audio) {
                case .authorized: break
                case .notDetermined:
                    AVCaptureDevice.requestAccess(for: .audio) { _ in }
                    return "Allow Muskey to use the microphone on the Mac, then press Record again"
                default:
                    return "Muskey isn't allowed to use the Mac's microphone. Allow it on the Mac in System Settings > Privacy & Security > Microphone"
                }
            }
            log("remote: recording from the Mac's microphone")
            startMic(headless: WebRemote.headless == true)
            return nil
        case "stop":
            guard micRecorder != nil else { return "Nothing records" }
            stopMic()
            return nil
        case "cancel":
            guard micRecorder != nil else { return "Nothing records" }
            cancelMic()
            return nil
        case "pause", "resume":
            guard micRecorder != nil, model.mic?.finishing != true else { return "Nothing records" }
            if model.mic?.failed == true { return "No microphone input" }
            pauseMic(action.action == "pause")
            return nil
        case "sensitivity", "toggle":
            let live = micRecorder != nil && model.mic?.finishing != true
            guard var analysis = live ? model.mic?.analysis : recordingPath != nil ? model.recording : nil else {
                return "No recording plays"
            }
            if action.action == "toggle", let at = action.at {
                analysis.toggle(at: at)
            } else {
                analysis.sensitivity = RecordingSensitivity(silence: action.silence ?? analysis.sensitivity.silence,
                                                            noise: action.noise ?? analysis.sensitivity.noise,
                                                            speech: action.speech ?? analysis.sensitivity.speech)
            }
            if live { editMic(analysis) } else { editRecording(analysis) }
            return nil
        default:
            return "Unknown action"
        }
    }

    /// The recording for the phone while a microphone records.
    @MainActor private func remoteMicState() -> WebRemote.State.Mic? {
        guard let mic = model.mic else { return nil }
        return WebRemote.State.Mic(
            source: mic.phone ? "phone" : "mac", device: mic.device, tried: mic.tried, seconds: model.micMeter.seconds,
            level: Double(model.micMeter.level), heard: mic.current?.rawValue, key: mic.key?.code, heardMusic: mic.heardMusic,
            finishing: mic.finishing, failed: mic.failed, paused: mic.paused, sensitivity: Self.remoteSensitivity(mic.analysis.sensitivity),
            marks: Dictionary(uniqueKeysWithValues: mic.marks.map { ($0.key.rawValue, ($0.value * 1000).rounded() / 1000) }),
            parts: Self.remoteParts(mic.analysis, live: true)
        )
    }

    @MainActor private func remoteRecordingState() -> WebRemote.State.Recording? {
        guard let recording = model.recording, recordingPath != nil, playsInFilePlayer else { return nil }
        return WebRemote.State.Recording(sensitivity: Self.remoteSensitivity(recording.sensitivity), parts: Self.remoteParts(recording))
    }

    private static func remoteSensitivity(_ sensitivity: RecordingSensitivity) -> WebRemote.State.Sensitivity {
        WebRemote.State.Sensitivity(silence: sensitivity.silence, noise: sensitivity.noise, speech: sensitivity.speech)
    }

    private static func remoteParts(_ analysis: RecordingAnalysis, live: Bool = false) -> WebRemote.State.Parts {
        let pieces = analysis.pieces().map { piece -> [WebRemote.State.PartValue] in
            [.number(piece.range.lowerBound), .number(piece.range.upperBound), .text(piece.kind.rawValue), .number(piece.included ? 1 : 0)]
        }
        let levels = Data(analysis.levels.map { UInt8(min(255, max(0, (($0 + 60) / 60 * 255).rounded()))) })
        let scored = live ? Double((analysis.music.lastIndex(where: { $0 >= 0 }) ?? -1) + 1) * RecordingAnalysis.cell : nil
        return WebRemote.State.Parts(duration: analysis.duration, pieces: pieces, levels: levels.base64EncodedString(), scored: scored)
    }

    /// The backspins that the Mac's output played, for the phone's record, which spins back whether the HUD shows or not.
    private var remoteRewinds = 0
    private var remoteRewoundAt = Date.distantPast

    /// The output stepped back in the song: the records on the HUD and on the phone turn back.
    private func recordRewound() {
        if model.shown { model.rewinds += 1 }
        remoteRewinds += 1
        remoteRewoundAt = Date()
    }

    /// The key of the song that plays: the HUD's while it is up, and the menu bar's while it is closed, since the HUD
    /// keeps the key of the last song that it showed.
    @MainActor private func remoteKey(_ track: NowPlaying.Track?) -> DetectedKey? {
        if state != .idle { return model.key }
        guard let songKey, songKey.song == nil || songKey.song == track?.song else { return nil }
        return songKey.key
    }

    /// The source of the song for the badge on the phone's cover, kept for the file that Muskey Player plays, since
    /// finding a download's link reads the index of links.
    private var remoteSourceCache: (path: String, kind: String)?

    @MainActor private func remoteSource(_ track: NowPlaying.Track?) -> (kind: String?, app: String?) {
        guard playsInFilePlayer, let path = filePlayer.current?.path else {
            return track?.bundleID.map { ("app", $0) } ?? (nil, nil)
        }
        if let cached = remoteSourceCache, cached.path == path { return (cached.kind, nil) }
        let cache = LinkCache()
        var kind = "file"
        if path.hasPrefix(cache.folder.path), let host = cache.link(ofFile: path)?.host?.lowercased() {
            kind = host.hasSuffix("spotify.com") ? "spotify" : host.hasSuffix("youtube.com") || host == "youtu.be" ? "youtube" : "link"
        }
        remoteSourceCache = (path, kind)
        return (kind, nil)
    }

    /// Whether the song plays, counting a play or pause asked for in the last 1.5 seconds that the player hasn't reported.
    @MainActor private func remotePlaying(_ track: NowPlaying.Track?) -> Bool? {
        if let guess = playGuess, Date().timeIntervalSince(guess.at) < 1.5 { return guess.playing }
        return track?.playing
    }

    /// A phone picked **Phone** in the web remote, and listens in place of the Mac.
    private var phoneListening = false
    /// The phone hears what the pitch change plays, which is every app, while the Mac's output is muted. This needs System
    /// Audio Recording. Without it, Muskey Player sends the phone the sound of its songs itself.
    private var phoneHearsMac = false
    private var phoneWatch: Timer?
    /// Another app plays a song that the phone can't hear, since Muskey isn't allowed to record that app. The page reads it
    /// in the state and goes back to the Mac.
    private var phoneDeaf = false
    /// The phone was picked and no song played on it yet, so another app's song may ask for the permission.
    private var phoneMayAsk = false
    private var phoneWait: DispatchWorkItem?

    @MainActor private func phoneListens(_ on: Bool) {
        guard on != phoneListening else { return }
        phoneListening = on
        phoneMayAsk = on
        updateWatching(shown: model.shown)
        syncPhone()
        if !on { log("remote: no phone listens, the Mac's sound is back as it was") }
    }

    /// Picks what the phone hears. The song, the player and the permission can change while it listens, so this runs on every
    /// report of Now Playing too. The last phone leaving puts the sound back as it was.
    private func syncPhone() {
        let granted = phoneListening && AudioCapturePermission.granted
        filePlayer.setPhone(phoneListening && !granted)
        if granted != phoneHearsMac { granted ? hearMacOnPhone() : endHearingMac() }
        guard phoneListening, !granted, !playerShiftable else {
            // A song played on the phone: another app's song that follows it never asks for the permission.
            if phoneListening, !granted { phoneMayAsk = false }
            return forgetPhoneWait()
        }
        guard otherAppPlays else { return forgetPhoneWait() }
        // A phone picks itself a moment before it opens a song, while the last song of another app still plays.
        guard phoneWait == nil, !phoneDeaf else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            phoneWait = nil
            guard phoneListening, !phoneHearsMac, !playerShiftable, otherAppPlays else { return }
            guard phoneMayAsk, AudioCapturePermission.status == .undetermined else { return phoneCantHear() }
            phoneMayAsk = false
            AudioCapturePermission.request { [weak self] granted in
                guard let self, phoneListening else { return }
                granted ? syncPhone() : phoneCantHear()
            }
        }
        phoneWait = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.phonePatience, execute: work)
    }

    private static let phonePatience = 2.0
    /// Muskey Player's song runs, also while macOS names another app as the one that plays.
    private var playerRuns = false {
        didSet { if playerRuns != oldValue, phoneListening { syncPhone() } }
    }
    /// Another app plays a song, no song opens in Muskey Player, and none runs there that the phone still hears.
    private var otherAppPlays: Bool {
        model.opening == nil && !(playerRuns && filePlayer.hasSong)
            && nowPlaying.player.map { $0.playing && $0.bundleID != FilePlayer.bundleID } == true
    }

    private func forgetPhoneWait() {
        phoneWait?.cancel()
        phoneWait = nil
        phoneDeaf = false
    }

    private func phoneCantHear() {
        log("remote: a phone listens to another app's song, but system audio recording is not allowed", .notice)
        phoneDeaf = true
    }

    private func hearMacOnPhone() {
        phoneHearsMac = true
        pitch.speakersSilent = true
        muteForRemote()
        if !pitch.running { startPitch() }
        // Anything that stopped the pitch change, like a device change or a failed start, is undone while the phone
        // listens, or it would hear silence while the muted Mac plays.
        phoneWatch = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.phoneHearsMac, !self.pitch.running, AudioCapturePermission.granted else { return }
                self.startPitch()
            }
        }
    }

    private func endHearingMac() {
        phoneHearsMac = false
        phoneWatch?.invalidate()
        phoneWatch = nil
        pitch.speakersSilent = false
        restoreRemoteMute()
        stopPitchIfUnwanted()
    }

    private var remoteWarmedAt = Date.distantPast

    /// The region loop from the phone: a tap on its loop button works as R does, a drag across the waveform sets the
    /// loop where the finger went, and a handle moves one end.
    /// Answers why nothing was done, for the phone to show.
    @MainActor private func remoteLoop(_ action: WebLoop) -> String? {
        switch action.action {
        case "press":
            guard model.seekable || model.loop != nil else { return Self.cantMove }
            pressLoop(snapping: true, behind: min(action.behind ?? 0, 10))
        case "set":
            guard let start = action.start, let end = action.end, end > start + 0.25 else { return nil }
            guard model.seekable else { return Self.cantMove }
            let duration = nowPlaying.track?.duration ?? end
            loopSnap?.cancel()
            withAnimation(.easeOut(duration: 0.2)) { model.loop = LoopRegion(start: max(0, start), end: min(end, duration)) }
            loopSong = nowPlaying.track?.song
            log(String(format: "region loop from the phone: %.2f s to %.2f s", start, end))
            applyLoop()
        case "move":
            guard let loop = model.loop, let seconds = action.seconds else { return nil }
            let end: LoopEnd = action.which == "end" ? .end : .start
            setLoopEnd(end, loop.clamped(end, seconds, duration: nowPlaying.track?.duration ?? .infinity))
        default:
            clearLoop()
        }
        return nil
    }

    private static let cantMove = "The player can't move this song now"

    /// A phone shows the song, so the stems model is loaded as it is for a pointer over the HUD, and a tap on an
    /// instrument starts the stems in a second instead of waiting for the model. It is freed 15 minutes after the
    /// phone stops asking, as after the HUD closes.
    /// The instruments that get a waveform each on the phone while some are muted: up to three of those that play,
    /// the ones with the most sound in the song.
    /// The instruments whose rows the phone's waveform gets: every one that has a row, while some instrument is off or
    /// turned down to nothing. The phone shows the ones that play, as lanes or mixed in one row.
    @MainActor private func remoteLanes(_ wave: SongWaveform) -> [Stem] {
        guard let stems = wave.stems, !model.stemsMuted.isEmpty || model.stemVolumes.values.contains(where: { $0 <= 0.01 }) else { return [] }
        return Stem.shown.filter { stems[$0.rawValue]?.isEmpty == false }
    }

    /// The version of the waveform that `/api/waveform` gives the phone. It changes when more of the song is heard, and
    /// when the phone's waveforms per instrument change or fill in. With the HUD's waveform turned off, a file of Muskey
    /// Player has a version of its own, since the phone gets the waveform read from the file.
    @MainActor private func remoteWaveVersion() -> Int? {
        guard let wave = model.wave.waveform else {
            guard playsInFilePlayer, let path = filePlayer.current?.path else { return nil }
            return path.hashValue
        }
        return remoteLanes(wave).reduce(wave.levels.count &* 7919 &+ wave.levels.reduce(0) { $0 + ($1 > 0 ? 1 : 0) }) { hash, stem in
            hash &* 31 &+ (stem.rawValue &+ 1) &* 1_000_003 &+ (wave.stems?[stem.rawValue]?.reduce(0) { $0 + ($1 > 0 ? 1 : 0) } ?? 0)
        }
    }

    /// The waveform of the file that Muskey Player plays, for a phone while the HUD keeps none: from the cache of
    /// waveforms, or read from the file once. A file that can't be read isn't read again for every request.
    private var remoteFileWave: (key: String, waveform: SongWaveform?)?

    @MainActor private func remoteFileWaveform() async -> SongWaveform? {
        guard playsInFilePlayer, let path = filePlayer.current?.path, let key = WaveformStore.key(file: path) else { return nil }
        if let kept = remoteFileWave, kept.key == key { return kept.waveform }
        var waveform = WaveformStore.load(key)
        if waveform == nil {
            waveform = await WaveformReader.read(URL(fileURLWithPath: path))
            if let waveform { WaveformStore.save(waveform, as: key) }
        }
        remoteFileWave = (key, waveform)
        return waveform
    }

    /// The phone showed the song that plays a moment ago: its state is asked for every 1.5 seconds while it does.
    private var remoteSongSeenAt = Date.distantPast
    private var phoneShowsSong: Bool { Date().timeIntervalSince(remoteSongSeenAt) < 5 }

    /// A phone has the page open: it asks for the state every second and a half. The helper that names the song
    /// runs for it, or the page would show nothing playing with the HUD closed.
    private var phonePolledAt = Date.distantPast
    private var phonePollEnd: DispatchWorkItem?
    private var phoneWatches: Bool { Date().timeIntervalSince(phonePolledAt) < 6 }

    @MainActor private func phonePolled() {
        phonePolledAt = Date()
        if !nowPlaying.watching { updateWatching(shown: model.shown) }
        phonePollEnd?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            updateWatching(shown: model.shown)
        }
        phonePollEnd = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 6.5, execute: work)
    }

    @MainActor private func remoteSongShown() {
        remoteSongSeenAt = Date()
        // A song from another app gets its waveforms per instrument from what its stems play, which the stem meters
        // read, also while the HUD is hidden.
        if !model.shown, stemMeterClock == nil, model.stemsEngaged { updateStemMeters(shown: false) }
        guard Date().timeIntervalSince(remoteWarmedAt) > 60 else { return }
        remoteWarmedAt = Date()
        guard StemModel.installed, pitch.stemsFeed == nil else { return }
        StemModel.warmUp()
        if !model.shown { prepareStemModel(shown: false) }
    }

    /// The Mac's name as Settings > General > Sharing shows it, read once without a lookup on the network.
    private static let macName = SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "Mac"

    /// Answers why nothing was done, for the phone to show.
    @MainActor private func remoteTransport(_ request: WebTransport) -> String? {
        switch request.action {
        // The page asks for the state that its button shows the opposite of, so a tap on a page that is behind the
        // Mac does nothing instead of the reverse.
        case "play", "pause":
            let playing = remotePlaying(nowPlaying.track) ?? false
            // A song that plays while the microphone records would be recorded too.
            if micRecorder != nil, request.action == "play" { return "The Mac is recording. Stop the recording first" }
            if request.action == "play" ? !playing || model.phase == .idle : playing { playPause() }
        case "back", "forward":
            guard model.seekable, songRecording == nil else { return Self.cantMove }
            seek(by: request.action == "back" ? -5 : 5)
        case "start":
            guard model.seekable, songRecording == nil else { return Self.cantMove }
            if model.restartable { startOver() } else { seek(to: 0, flash: "0%") }
        case "next", "previous":
            guard nowPlaying.track?.title?.isEmpty == false, songRecording == nil else { return "Nothing plays on the Mac" }
            // Next on Muskey Player's last song and Previous on its first one do nothing, as the phone's double tap on
            // the record expects.
            if playsInFilePlayer, !(request.action == "next" ? filePlayer.hasNext : filePlayer.hasPrevious) { return nil }
            skip(request.action == "next" ? 1 : -1)
        case "seek":
            guard let seconds = request.seconds, let duration = nowPlaying.track?.duration, duration > 0, model.seekable, songRecording == nil else {
                return Self.cantMove
            }
            seek(to: seconds, flash: "\(Int((seconds / duration * 100).rounded()))%")
        default: break
        }
        return nil
    }

    /// Jobs from the phone that run with the HUD hidden.
    private var headlessJobs = 0

    /// The last job from the phone that ran with the HUD hidden ended: the hidden HUD closes, and the next request
    /// starts a new one. The changes keep running, as after a HUD is closed on the Mac.
    @MainActor private func endHeadlessJob() {
        headlessJobs = max(0, headlessJobs - 1)
        guard headlessJobs == 0, panel.headless else { return }
        if state != .idle, model.mic == nil { dismiss() }
        panel.headless = false
    }

    /// Someone at the Mac asked for the HUD while it ran hidden for the phone, so it shows from now on.
    private func revealHeadless() {
        guard panel.headless else { return }
        panel.headless = false
        log("the HUD that ran hidden for the phone shows")
        guard state != .idle else { return }
        panel.present()
        panel.setInteraction(clickable: true, keyboard: model.picking)
    }

    @MainActor private func cliWait(_ job: CLIJob, seconds: Double, until: @escaping () -> Bool, then: @escaping () -> Void) {
        Task { @MainActor in
            let deadline = Date().addingTimeInterval(seconds)
            while !until() {
                guard !job.cancelled, !job.done else { return }
                guard Date() < deadline else { return job.fail(job.step == "Listening" ? "no key was found for the song that plays" : "the song didn't play in Muskey") }
                try? await Task.sleep(for: .seconds(0.25))
            }
            then()
        }
    }

    @MainActor private func cliApply(_ request: CLIRequest, job: CLIJob, notes: [String] = []) {
        var said: [String] = []
        if let text = request.key, let key = model.key {
            guard let shift = key.cliShift(to: text) else { return job.fail("unknown key \"\(text)\"") }
            change(to: shift.semitones, relative: shift.relative)
            said.append("in \(model.heard?.name ?? text)" + (shift.semitones == 0 ? "" : " (\(Shift.text(model.shift)))"))
        } else if model.shift != 0, let heard = model.heard {
            // A song keeps the changes that were made to it before, so the answer names those as well.
            said.append("in \(heard.name) (\(Shift.text(model.shift)))")
        }
        if let speed = request.speed {
            playSpeed(min(max(speed, 0.5), fastestSpeed))
        }
        if request.speed != nil || abs(currentSpeed - 1) > 0.001 {
            said.append(String(format: "at %.0f%% speed", currentSpeed * 100))
        }
        var region: ClosedRange<Double>?
        if request.from != nil || request.to != nil, let duration = nowPlaying.track?.duration, duration > 0 {
            let start = max(0, request.from ?? 0), end = min(duration, request.to ?? duration)
            if end > start + 0.25 {
                setNotesLoop(start, end)
                region = start ... end
                let clock = { (seconds: Double) in String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60) }
                said.append("looping \(clock(start)) to \(clock(end))")
            }
        }
        if request.stems != nil || request.mute != nil {
            setStems(Stem.muted(playing: request.stems, mute: request.mute, shown: Stem.shown))
            said.append(request.stems != nil ? "only \(request.stems!.joined(separator: ", "))" : "without \(request.mute!.joined(separator: ", "))")
        }
        if let name = request.notes {
            guard playsInFilePlayer, let path = filePlayer.current?.path, let track = nowPlaying.track else {
                return job.fail("the song didn't play in Muskey, so its notes can't be transcribed")
            }
            let stems = notesStems
            let stem = name == "auto"
                ? richestNotesStem(stems, in: region) ?? lastNotesStem.flatMap { stems.contains($0) ? $0 : nil } ?? (stems.contains(.bass) ? .bass : stems[0])
                : stems.first { $0.name.lowercased() == name }
            guard let stem else { return job.fail("the \(name) can't be transcribed") }
            openNotes(path: path, track: track, stem: stem, region: region)
            said.append("transcribing the \(stem.name.lowercased())")
        }
        let title = model.track?.title ?? "the song"
        job.finish(([urlsPlaying(request) ? "Playing \(title)" : "Listening to \(title)"] + said + notes).joined(separator: ", "))
    }

    private func urlsPlaying(_ request: CLIRequest) -> Bool { !request.inputs.isEmpty }

    /// The songs of Recents for the web remote, with their details read once and kept with the rows of the record's
    /// back, and the key and tempo that Muskey knows for each.
    @MainActor private func remoteRecents() async -> [QueueItem] {
        var rows: [QueueItem] = []
        for entry in RecentSongs.load() where !FilePlayer.isFolder(entry.url) {
            let id = entry.url.absoluteString
            var row = recentRows[id] ?? QueueItem(url: entry.url, cached: entry.song)
            if !row.read, let file = row.file, !Volumes.remote(file.path), FileManager.default.fileExists(atPath: file.path) {
                row.apply(await QueueItem.details(file, name: entry.url.isFileURL ? nil : SongName.link(entry.url)))
                recentRows[id] = row
            } else if recentRows[id] == nil {
                // A row whose file is gone is kept too, or it would be built again at every question of the phone.
                recentRows[id] = row
            }
            let song: [String?] = [row.title, row.artist, row.album]
            if row.key == nil { row.key = knownKey(for: song)?.key }
            if row.bpm == nil { row.bpm = knownTempo(for: song)?.bpm }
            rows.append(row)
        }
        return rows
    }

    /// Counts what was opened, so a folder that was still being read when something else was opened doesn't replace it.
    private var opensAsked = 0

    /// A folder opens as its songs and the songs of its subfolders, read off the main thread, with the folder that each
    /// song came from. Files and links pass through at once.
    private func withFolders(_ urls: [URL], then open: @escaping ([URL], [URL: URL]) -> Void) {
        opensAsked += 1
        guard urls.contains(where: FilePlayer.isFolder) else { return open(urls, [:]) }
        let asked = opensAsked
        Task { @MainActor [weak self] in
            let expanded = await Task.detached(priority: .userInitiated) {
                urls.map { url in FilePlayer.isFolder(url) ? (url, FilePlayer.songs(in: url)) : (url, [url]) }
            }.value
            // A big folder, or one on a network volume, can take seconds to read. A song opened meanwhile stays.
            guard let self, asked == opensAsked else { return }
            var songs: [URL] = []
            var folders: [URL: URL] = [:]
            for (opened, found) in expanded {
                if found.isEmpty { filePlayer.noSongs(in: opened) }
                for song in found where song != opened { folders[song] = opened }
                songs += found
            }
            if !songs.isEmpty { open(songs, folders) }
        }
    }

    // MARK: A song that opens

    /// A person opens a song right now, so a step that it starts with shows the HUD. A song of the queue that starts
    /// to download when the one before it ends leaves a closed HUD closed, and shows in the activity pill.
    private var raisesHUD = false
    /// A person opened a song (Open File…, a drop, the vinyl cabinet, Recents, the phone), so its listen shows the HUD
    /// even when the HUD was closed. When Muskey Player moves on to the next song by itself, or with the media keys or
    /// the mini player, a HUD that the person closed stays closed.
    private var openedByPerson = false
    /// The HUD was closed when the song started to open, so Cancel closes it again.
    private var raisedForOpening = false
    /// Continue in Background over a song with changes: the HUD shows that song again, and the song that opens shows
    /// in the activity pill until it plays.
    private var openingInBackground = false
    /// The step that the log named last, which a song that keeps opening in the background still has.
    private var loggedOpening: OpeningState?

    /// The HUD shows the song that opens, and the activity pill shows it while the HUD is closed.
    private func syncOpening() {
        let actual = OpeningState(openActivity)
        // One line per step, not per part done.
        if actual?.step != loggedOpening?.step || actual?.failed != loggedOpening?.failed {
            log(actual.map { "opening: \($0.step ?? "failed")" } ?? "opening: done")
        }
        loggedOpening = actual
        if actual == nil { openingInBackground = false }
        let opening = openingInBackground ? nil : actual
        let started = model.opening == nil && opening != nil
        // The HUD shows the record of a song, which stays where it is: the glass keeps its size until the song has
        // opened. Karaoke, the shortcuts and the stem picker of T have no record at that place.
        if started, state != .idle, model.phase == .listening || model.phase == .done, model.track?.title?.isEmpty == false {
            model.openingOverSong = true
            let plain = !model.lyricsFocus && !model.shortcuts && model.notesPicking == nil && model.saving == nil
            model.openingGlass = plain && model.glassFrame.width > 0 ? model.glassFrame.size : nil
        }
        if model.opening != opening { model.opening = opening }
        syncOpeningRecord()
        if opening != nil {
            if state == .idle, raisesHUD {
                session += 1
                state = .showing
                model.key = nil
                model.phase = .idle
                model.sources = false
                model.shown = true
                raisedForOpening = true
                // A HUD that closed while the song kept opening has no record to keep in place any more.
                model.openingGlass = nil
                panel.present()
                // The buttons take clicks also on a HUD that closed while the song kept opening and opens again.
                panel.setInteraction(clickable: true, keyboard: false)
                log("the HUD shows the song that opens")
            }
            // A listen and its result can leave the glass without clicks, and Cancel and Retry need them. The key
            // picker already takes them, with the keyboard, which it keeps.
            if started, state != .idle, !model.picking { panel.setInteraction(clickable: true, keyboard: false) }
        }
        syncActivityPill()
        updateHoverKeys()
    }

    /// A song that plays while another one opens keeps its record in the HUD, from the moment that it plays until
    /// the other song has opened. A HUD that the link opened learns the song a moment later.
    private func syncOpeningRecord() {
        guard model.opening != nil else {
            if model.openingOverSong { model.openingOverSong = false }
            if model.openingGlass != nil { model.openingGlass = nil }
            return
        }
        if !model.openingOverSong, model.playing, model.track?.title?.isEmpty == false { model.openingOverSong = true }
    }

    /// Continue in Background, and Backspace: the song keeps opening in the activity pill, and the HUD opens again when
    /// it plays. Over a song that plays with changes (a pitch or tempo change, stems, a loop, karaoke or the key
    /// picker), the HUD goes back to that song. Otherwise it closes.
    private func continueOpeningInBackground() {
        guard model.opening != nil else { return }
        let changed = changesRun || model.loop != nil || model.lyricsFocus || model.picking
        guard model.openingOverSong, changed, !raisedForOpening else {
            log("opening continues in the background")
            return dismiss()
        }
        log("opening continues in the background, back to the song that plays")
        openingInBackground = true
        syncOpening()
    }

    /// The pill at the top right shows a song that opens only while the HUD doesn't, and a save once that is done.
    private func syncActivityPill() {
        activityPill.show(pillShown)
    }

    private var pillShown: OpenActivity? {
        let order: [OpenActivity?] = [pillOnHUD ? nil : openActivity, saveActivity, songsActivity, linkActivity, albumActivity, accurateActivity]
        return order.lazy.compactMap { $0 }.first
    }

    /// The pill shows the accurate separation, so its buttons act on that.
    private var pillShowsAccurate: Bool { accurateActivity != nil && pillShown == accurateActivity }

    /// The HUD shows the song that opens, so the pill leaves it out.
    private var pillOnHUD: Bool { state != .idle && model.saving == nil && !openingInBackground }

    /// The pill shows what the link hotkey does, so its buttons act on that.
    private var pillShowsLink: Bool {
        linkActivity != nil && saveActivity == nil && (pillOnHUD || openActivity == nil)
    }

    /// The ✕ of a download in the pill: the song of the link hotkey or its install of yt-dlp, a song that opens in
    /// Muskey Player, or an album, which asks whether to keep the songs that finished.
    private func stopDownload(_ activity: OpenActivity) {
        switch activity {
        case .separating:
            log("accurate stems: stopped from the pill")
            accurate.cancel()
        case .addingSong:
            MainActor.assumeIsolated { LinkAdder.shared.cancelSong() }
        case .installing where pillShowsLink:
            MainActor.assumeIsolated { LinkAdder.shared.dismiss() }
        case .opening, .installing:
            log("the song that opens was stopped from the pill")
            cancelOpening()
        default:
            break
        }
    }

    /// Cancel, and the ✕ of a failure: the HUD shows what it showed before, or closes if the song opened it.
    private func cancelOpening() {
        filePlayer.dismiss()
        guard raisedForOpening else {
            // A result that was about to hide waited for the song, and hides now.
            if state == .showing, model.phase == .done, !model.picking, let delay = resultHideDelay { dismiss(after: delay) }
            return
        }
        raisedForOpening = false
        if model.phase == .idle { dismiss() }
    }

    // MARK: Chords

    /// The beats and the chords of each file that Muskey Player played while the lyrics showed, until Muskey quits.
    private var grids: [String: SongGrid] = [:]
    private var gridTask: (path: String, task: Task<Void, Never>)?

    /// The file that plays in Muskey Player gets its chords once the lyrics show, in about 2 seconds for a song of 5
    /// minutes, off the main thread.
    private func syncChords() {
        let path = playsInFilePlayer ? filePlayer.current?.path : nil
        if let task = gridTask, task.path != path {
            task.task.cancel()
            gridTask = nil
        }
        guard let path else { return fitChords() }
        if grids[path] != nil || !model.lyricsShown || gridTask != nil { return fitChords() }
        let duration = model.track?.duration
        gridTask = (path, Task { @MainActor [weak self] in
            let url = URL(fileURLWithPath: path)
            let seconds: Double = if let duration { duration } else { await ChordDetector.duration(url) }
            let grid = await Task.detached(priority: .utility) { await ChordDetector.analyse(url, duration: seconds) }.value
            guard let self, !Task.isCancelled else { return }
            gridTask = nil
            if let grid {
                grids[path] = grid
                log("chords: \(grid.chords.count) chords over \(grid.beats.count) beats")
            } else {
                log("chords: none found")
            }
            fitChords()
        })
    }

    /// The chords of the song that plays, with the mode that its key gives each root, over the lyrics unless the Chords
    /// pill hid them. Hidden chords are still found, so that the pill shows them again at once.
    private func fitChords() {
        let path = playsInFilePlayer ? filePlayer.current?.path : nil
        let fitted = path.flatMap { grids[$0] }?.fitted(to: songKey?.key) ?? []
        if model.chordsFound != !fitted.isEmpty { model.chordsFound = !fitted.isEmpty }
        let shown = prefs.lyricsChords ? fitted : []
        if model.chords != shown { model.chords = shown }
    }

    /// The Chords pill: shows or hides the chords over the lyrics, for this song and the next ones.
    private func toggleChords() {
        prefs.lyricsChords.toggle()
        log(prefs.lyricsChords ? "chords shown" : "chords hidden")
        withAnimation(.smooth(duration: 0.25)) { fitChords() }
    }

    private func setCapo(_ fret: Int) {
        let fret = min(11, max(0, fret))
        guard fret != model.capo else { return }
        model.capo = fret
        log(fret == 0 ? "no capo" : "capo on fret \(fret)")
    }

    // MARK: Notes

    private let notesWindow = NotesWindowController()
    /// The whole song was looped when R went down in the notes window, so a hold of that R leaves the loop cleared.
    private var notesSongLooped = false
    private var notesTask: Task<Void, Never>?
    private var notesWork: Task<[TranscribedNote], Error>?
    /// The song whose stems the notes wait for. Another song doesn't stop the separation of its whole song.
    private var notesStemsPath: String?
    private var notesSinks: Set<AnyCancellable> = []
    private var notesDownloads: Set<AnyCancellable> = []
    /// The stem picked last, which the picker starts on.
    private var lastNotesStem: Stem?

    /// The stems that the picker offers: every stem but the drums, which Dettato's transcriber doesn't hear.
    private var notesStems: [Stem] { Stem.shown.filter { $0 != .drums } }

    /// The bytes of the models that transcribing needs and that aren't installed: the stems model and Dettato.
    private var notesMissing: Int? {
        MainActor.assumeIsolated {
            let bytes = (ModelDownload.dettato.installed ? 0 : ModelDownload.dettato.size) + (StemModel.isInstalled(.stems) ? 0 : ModelDownload.stems.size)
            return bytes > 0 ? bytes : nil
        }
    }

    /// T shows the stems to transcribe in place of the key column, and hides them again.
    private func toggleNotesPicker() {
        if model.notesPicking != nil { return closeNotesPicker() }
        let stems = notesStems
        model.queueShown = false
        // A song from another app is transcribed from what Muskey heard of it, which its waveform's recorder keeps.
        let live = !playsInFilePlayer
        let recorder = live ? liveRecorder : nil
        let region = notesRegion(recorder: recorder, live: live)
        let selected = shownNotesStem(stems) ?? richestNotesStem(stems, in: region) ?? lastNotesStem.flatMap { stems.contains($0) ? $0 : nil }
            ?? (stems.contains(.bass) ? .bass : stems[0])
        model.notesPicking = NotesPicking(stems: stems, selected: selected, available: live ? recorder?.captures == true : true,
                                          duration: model.track?.duration, heard: live ? recorder?.capturedSeconds ?? 0 : nil, missing: notesMissing,
                                          region: region)
        log("notes: picker shown" + (live ? String(format: " for a song from another app, %.0f s heard", recorder?.capturedSeconds ?? 0) : "")
            + (region.map { String(format: ", with the region loop from %.1f s to %.1f s", $0.lowerBound, $0.upperBound) } ?? ""))
        updateHoverKeys()
        keepHover()
    }

    /// SwiftUI's hover ends when the layout changes under a pointer that stays still, and doesn't start again while the
    /// pointer moves on the glass, only once it leaves and comes back. That left the keys over the HUD off for a pointer
    /// resting on the HUD when the waveform arrived. Each move of the pointer sets the hover from where it is.
    private func followPointer() {
        // The windows above the library are read only when a hover would start, not on every move.
        let on = panel.pointerOnGlass && (model.hovering || !dockedHUDCovered)
        guard model.hovering != on else { return }
        if Self.logKeys { log("hover \(on ? "started" : "ended") with a move of the pointer", .debug) }
        model.hovering = on
    }

    // MARK: Focus over the waveform

    /// The app that was in front when the pointer came over the waveform and made Muskey the active app. macOS sends
    /// trackpad gestures like a pinch only to the active app, so the waveform zooms with a pinch only while Muskey is
    /// active. Only that app gets the front back, when the pointer leaves the waveform: a Muskey that was made active
    /// any other way stays active.
    private var focusReturn: NSRunningApplication?
    private var focusWork: DispatchWorkItem?
    /// The pointer came over a waveform that zooms with a pinch with a move, and nothing covers it, as `hoverFocus`
    /// saw last.
    private var pointerOverWaveform = false
    /// The key picker takes the keyboard back from the app that got the front back, until then.
    private var pickerKeyboardUntil: Date?
    /// The last window logged above the glass, so a pointer that moves over it logs it once.
    private var coverLogged = 0
    private var tookFrontAt = Date.distantPast

    /// Makes Muskey the active app a moment after the pointer comes over the waveform, where a pinch zooms, and gives
    /// the front back to the app that had it a moment after the pointer leaves. The rest of the HUD takes clicks and
    /// keys without Muskey being active. A pointer that crosses the waveform on its way elsewhere, or a hover that ends
    /// for an instant while the layout changes, leaves the front where it is.
    private func hoverFocus(moved: Bool) {
        let over: Bool
        if !model.shown || !panel.pointerOnGlass || !waveformPinchable || !overWaveform(screen: NSEvent.mouseLocation, above: 16) {
            over = false
        } else if pointerOverWaveform {
            over = true
        } else {
            // A menu or another window above the glass gets the pointer, and a glass that appears or grows under a
            // pointer that rests there leaves the app in front alone until the pointer moves, since that app is
            // likely the one being typed in.
            // The window server can still let the pointer through the panel for an instant after it starts taking the
            // mouse, and then names a window below it, which doesn't count.
            let hit = moved ? NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) : panel.windowNumber
            // Windows of the window server itself and the ones at the level of the screen saver and above, like the
            // cursor and screen overlays, cover nothing (a window at level 2147483646 can sit over the whole HUD).
            let top = Int(CGWindowLevelForKey(.screenSaverWindow))
            let cover = hit == panel.windowNumber ? nil : Self.otherAppWindow(hit).flatMap {
                $0.layer >= panel.level.rawValue && $0.layer < top && $0.owner != "Window Server" ? $0 : nil
            }
            over = moved && cover == nil
            if let cover, Self.logKeys, hit != coverLogged {
                coverLogged = hit
                log("focus: a window of \(cover.owner) at level \(cover.layer) is above the glass under the pointer", .debug)
            }
        }
        guard over != pointerOverWaveform else {
            // Something took the front while the pointer stayed over the waveform, like a song that opened from a link: the
            // next move of the pointer takes it again, at most once a second.
            if over, moved, focusWork == nil, Date().timeIntervalSince(tookFrontAt) > 1,
               let front = NSWorkspace.shared.frontmostApplication, front != .current {
                let work = DispatchWorkItem { [weak self] in self?.takeFront() }
                focusWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
            }
            return
        }
        pointerOverWaveform = over
        focusWork?.cancel()
        focusWork = nil
        if over {
            guard focusReturn == nil else { return }
            let work = DispatchWorkItem { [weak self] in self?.takeFront() }
            focusWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
        } else if focusReturn != nil {
            let work = DispatchWorkItem { [weak self] in self?.giveFrontBack() }
            focusWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + (model.shown ? 0.15 : 0), execute: work)
        }
    }

    private func takeFront() {
        focusWork = nil
        // A drag that comes over the HUD, like a file on its way to be dropped, keeps going in the app it started in.
        // Muskey counts as active while the key picker holds the keyboard with another app in front, so the app in
        // front decides.
        guard pointerOverWaveform, !dialogOpen, NSApp.modalWindow == nil, NSEvent.pressedMouseButtons == 0,
              let front = NSWorkspace.shared.frontmostApplication, front != .current
        else { return }
        focusReturn = front
        tookFrontAt = Date()
        if NSApp.windows.contains(where: { $0 !== panel && $0.isVisible && $0.styleMask.contains(.titled) }) {
            panel.holdsFront = true
            panel.makeKey()
            panel.makeMain()
        }
        NSApp.takeFocus()
        log("focus: Muskey is the active app while the pointer is over the waveform, in place of \(Self.appName(front))", .debug)
        logFront()
        // macOS can leave the other app in front, as right after it got the front back: Muskey asks once more.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, pointerOverWaveform, focusReturn != nil, let now = NSWorkspace.shared.frontmostApplication, now != .current else { return }
            log("focus: \(Self.appName(now)) stayed in front, Muskey asks for the front again", .debug)
            focusReturn = now
            NSApp.takeFocus()
            logFront()
        }
    }

    /// A window of Muskey that closes while the pointer is over the waveform leaves Muskey in front, as a pointer that
    /// came over it would, and the app that was in front before gets the front back once the pointer leaves it.
    private func frontAfterClose(_ app: NSRunningApplication) {
        guard pointerOverWaveform, model.shown else { app.activate(); return }
        focusReturn = app
        tookFrontAt = Date()
    }

    private func giveFrontBack() {
        focusWork = nil
        guard let app = focusReturn else { return }
        // A loop time being typed keeps the keyboard, and the front goes back once the field closes.
        if loopTyping { return }
        focusReturn = nil
        panel.holdsFront = false
        guard NSWorkspace.shared.frontmostApplication == .current else {
            return log("focus: another app became active while the pointer was over the waveform", .debug)
        }
        // A window of Muskey that took the keyboard while the pointer was over the waveform keeps the front: Settings, the
        // notes window, Open URL, a dialog.
        if let key = NSApp.keyWindow, key !== panel { return log("focus: \(key.title.isEmpty ? "another window" : key.title) keeps Muskey in front", .debug) }
        guard NSApp.modalWindow == nil, !dialogOpen, !app.isTerminated else { return }
        pickerKeyboardUntil = model.picking ? Date().addingTimeInterval(1) : nil
        NSApp.yieldActivation(to: app)
        app.activate()
        log("focus: \(Self.appName(app)) is the active app again, the pointer left the waveform", .debug)
        logFront()
    }

    /// With `--log-keys`, the app in front and the window with the keyboard, a moment after the front changed hands.
    private func logFront() {
        guard Self.logKeys else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else { return }
            let front = NSWorkspace.shared.frontmostApplication.map(Self.appName) ?? "no app"
            let keyboard = panel.isKeyWindow ? "the HUD" : NSApp.keyWindow.map { $0.title.isEmpty ? "\(type(of: $0))" : $0.title } ?? "no window of Muskey"
            log("focus: \(front) is in front, \(keyboard) has the keyboard", .debug)
        }
    }

    /// The key picker holds the keyboard while another app is in front, as it did before the pointer came over the
    /// HUD, so Escape and the arrow keys still reach it after the front goes back.
    private func keepPickerKeyboard() {
        guard let until = pickerKeyboardUntil else { return }
        pickerKeyboardUntil = nil
        guard Date() < until, model.picking, panel.isVisible else { return }
        // After the other app's window took the keyboard, which happens once Muskey stopped being active.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, model.picking, panel.isVisible, !panel.isKeyWindow else { return }
            panel.makeKey()
        }
    }

    private static func appName(_ app: NSRunningApplication) -> String {
        app.localizedName ?? app.bundleIdentifier ?? "another app"
    }

    /// The HUD in the library sits at the level of the windows of other apps, which can cover it. The keys over the HUD
    /// then stay off with the pointer on its glass, or they took keys like Space from the app in front.
    private var dockedHUDCovered: Bool {
        guard let dock = panel.dock, dock.windowNumber > 0,
              let above = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow, .excludeDesktopElements], CGWindowID(dock.windowNumber)) as? [[String: Any]]
        else { return false }
        // The window list counts from the top left of the main screen.
        let mouse = NSEvent.mouseLocation
        let point = CGPoint(x: mouse.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - mouse.y)
        let me = ProcessInfo.processInfo.processIdentifier
        // Only the windows of other apps at the level of normal windows, since invisible overlays at higher levels
        // cover every screen.
        return above.contains { info in
            guard (info[kCGWindowOwnerPID as String] as? Int32) != me, info[kCGWindowLayer as String] as? Int == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any], let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { return false }
            return rect.contains(point)
        }
    }

    /// The owner and the level of a window of another app.
    private static func otherAppWindow(_ number: Int) -> (owner: String, layer: Int)? {
        guard number > 0, NSApp.window(withWindowNumber: number) == nil,
              let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(number)) as? [[String: Any]])?.first
        else { return nil }
        return (info[kCGWindowOwnerName as String] as? String ?? "another app", info[kCGWindowLayer as String] as? Int ?? 0)
    }

    /// A layout that changes under a pointer that stays still can end SwiftUI's hover, which turns the keys over the
    /// HUD off until the pointer moves. They stay on while the pointer is still over the glass.
    private func keepHover() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, !model.hovering, panel.pointerOnGlass, !dockedHUDCovered else { return }
            log("hover kept after the layout changed under the pointer", .debug)
            model.hovering = true
        }
    }

    private func closeNotesPicker() {
        guard model.notesPicking != nil else { return }
        model.notesPicking = nil
        notesFullAfterDownload = false
        notesDownloads = []
        updateHoverKeys()
        keepHover()
    }

    /// The stem that the HUD shows on its own, which T picks first: the only stem with a waveform of its own, or else
    /// the only stem that plays.
    private func shownNotesStem(_ stems: [Stem]) -> Stem? {
        let lanes = model.wave.lanes && model.wave.waveform?.stems != nil ? stems.filter { model.wave.laneStems.contains($0) } : []
        if lanes.count == 1 { return lanes[0] }
        let playing = model.stemsEngaged ? Stem.shown.filter { !model.stemsMuted.contains($0) } : []
        return playing.count == 1 && stems.contains(playing[0]) ? playing[0] : nil
    }

    /// The stem that sounds the most in the part that T picks first, the region loop or the whole song, as the levels
    /// of the stems on the waveform show. Nil until the stems of the song are known.
    private func richestNotesStem(_ stems: [Stem], in region: ClosedRange<Double>?) -> Stem? {
        guard let waveform = model.wave.waveform else { return nil }
        let sounds = stems.compactMap { stem in
            waveform.sound(of: stem, from: region?.lowerBound ?? 0, to: region?.upperBound).map { (stem, $0) }
        }
        guard let richest = sounds.max(by: { $0.1 < $1.1 }), richest.1 > 0 else { return nil }
        log("notes: \(richest.0.name) sounds the most" + (region == nil ? "" : " in the region loop") + ": "
            + sounds.sorted { $0.1 > $1.1 }.map { "\($0.0.name) \($0.1)" }.joined(separator: ", "))
        return richest.0
    }

    /// The region loop that T offers to transcribe in place of the whole song, and picks first: both of its ends are
    /// set, and a song from another app was heard all through it.
    private func notesRegion(recorder: WaveformRecorder?, live: Bool) -> ClosedRange<Double>? {
        guard let loop = model.loop, let end = loop.end, end > loop.start + 0.25 else { return nil }
        let region = max(0, loop.start) ... end
        if live, recorder?.holds(region) != true {
            log(String(format: "notes: the region loop from %.1f s to %.1f s wasn't heard whole, only the whole song is offered", loop.start, end))
            return nil
        }
        return region
    }

    /// Tab or a click in T's picker: the whole song or the region loop.
    private func pickNotesPart(whole: Bool) {
        guard model.notesPicking?.region != nil, model.notesPicking?.wholeSong != whole else { return }
        model.notesPicking?.wholeSong = whole
        log("notes: the \(whole ? "whole song" : "region loop") is picked")
    }

    private func selectNotesStem(_ stem: Stem) {
        guard model.notesPicking?.stems.contains(stem) == true else { return }
        model.notesPicking?.selected = stem
    }

    /// Return or the honey button: downloads the models that are missing, then transcribes the stem. A song from
    /// another app is transcribed from what Muskey heard of it, and with `full` it plays to its end first.
    private func startNotes(full: Bool = false) {
        guard let picking = model.notesPicking, picking.available, picking.downloading == nil else { return }
        lastNotesStem = picking.selected
        let region = picking.transcribesRegion ? picking.region : nil
        // A region loop was heard whole, so it never waits for the rest of the song.
        if full, region == nil { notesFullAfterDownload = true }
        if notesMissing != nil { return downloadNotesModels() }
        let full = (full || notesFullAfterDownload) && region == nil
        notesFullAfterDownload = false
        guard let track = model.track else { return }
        if playsInFilePlayer {
            guard let path = filePlayer.current?.path else { return }
            closeNotesPicker()
            openNotes(path: path, track: track, stem: picking.selected, region: region)
        } else if let region {
            guard let recorder = liveRecorder, recorder.captures, recorder.holds(region) else { return }
            closeNotesPicker()
            openLiveNotes(recorder, track: track, stem: picking.selected, waiting: false, region: region)
        } else {
            guard let recorder = liveRecorder, recorder.captures else { return }
            let whole = recorder.firstGap == nil
            guard full && !whole || recorder.capturedSeconds >= 5 else { return }
            closeNotesPicker()
            openLiveNotes(recorder, track: track, stem: picking.selected, waiting: full && !whole)
        }
        // The HUD floats above every window, and the notes window takes the screen under it.
        dismiss()
    }

    /// ⌥↩ or Capture Full Song started the download of the models, and the song plays to its end once they are in.
    private var notesFullAfterDownload = false

    /// The recorder of the song from another app that plays, which keeps what Muskey heard of it.
    private var liveRecorder: WaveformRecorder? {
        guard !playsInFilePlayer, let recorder = waveformRecorder, let track = nowPlaying.track, recorder.song == track.song else { return nil }
        return recorder
    }

    /// A song from another app that plays to its end before its notes are transcribed: the window's notes, and the
    /// recorder that hears it, kept even after the song changes.
    private var liveCapture: (notes: NotesModel, recorder: WaveformRecorder, song: [String?])?
    private var liveCaptureTimer: Timer?

    /// The capture of a song from another app is written here for the beats, the stems and the notes, and deleted once
    /// the notes are done or the window closes, so no copy of the song stays on disk.
    private static func captureURL(_ key: String) -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "Muskey/Captures/\(key).wav")
    }

    /// Opens the notes window on a song from another app: transcribed now from what was heard, or once it played to
    /// its end (`waiting`), from the first part that wasn't heard.
    private func openLiveNotes(_ recorder: WaveformRecorder, track: NowPlaying.Track, stem: Stem, waiting: Bool, region: ClosedRange<Double>? = nil) {
        notesTask?.cancel()
        notesWork?.cancel()
        let path = Self.captureURL(recorder.key).path
        let title = track.title?.isEmpty == false ? track.title! : "Song"
        let notes = NotesModel(path: path, title: title, artist: track.artist, stem: stem, duration: track.duration ?? recorder.duration)
        notes.key = songKey?.key
        notes.region = region
        wireNotes(notes, song: track.song)
        notesWindow.show(notes)
        syncNotesPlaying()
        log(String(format: "notes: %@ of %@, from %.0f s heard of a song from another app%@%@", stem.name.lowercased(), title, recorder.capturedSeconds,
                   waiting ? ", after the rest of it plays" : "", Self.regionText(region)))
        guard waiting else { return transcribeCapture(recorder, notes: notes) }
        // The song goes back to the first part that wasn't heard, and plays to its end from there.
        let gap = recorder.firstGap ?? 0
        let now = track.position(at: Date()) ?? 0
        let from = gap < now - 1 && model.seekable ? gap : now
        notes.captureSeconds = max(1, notes.duration - from)
        notes.begin([.capture, .beats, .stems, .notes])
        notes.phase = .working(.capture, recorder.capturedShare)
        liveCapture = (notes, recorder, track.song)
        if from < now - 1 {
            seek(to: from, flash: "")
            log(String(format: "notes: the song moves back to %.1f s, the first part that wasn't heard", from))
        }
        if !track.playing { playPause() }
        liveCaptureTimer?.invalidate()
        liveCaptureTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.checkLiveCapture() }
        syncWaveform()
    }

    /// The song from another app plays on: the bar follows what was heard, and the notes are transcribed once the song
    /// was heard whole, reached its end or gave way to another song.
    private func checkLiveCapture() {
        guard let capture = liveCapture, notesWindow.model === capture.notes else { return stopLiveCapture() }
        let recorder = capture.recorder
        let share = recorder.capturedShare
        if capture.notes.phase.step == .capture { capture.notes.phase = .working(.capture, share) }
        let track = nowPlaying.track
        let otherSong = track?.song != capture.song
        let atEnd = !otherSong && (track?.position(at: Date())).map { $0 >= capture.notes.duration - 0.75 } == true
        guard recorder.firstGap == nil || otherSong || atEnd else { return }
        log(String(format: "notes: the song was heard %@, %.0f%% of it", recorder.firstGap == nil ? "whole" : otherSong ? "until another song played" : "to its end", share * 100))
        stopLiveCapture()
        transcribeCapture(recorder, notes: capture.notes)
    }

    private func stopLiveCapture() {
        liveCaptureTimer?.invalidate()
        liveCaptureTimer = nil
        guard liveCapture != nil else { return }
        liveCapture = nil
        syncWaveform()
    }

    /// Writes what was heard to the file of the notes, and transcribes it like a file of Muskey Player.
    private func transcribeCapture(_ recorder: WaveformRecorder, notes: NotesModel) {
        do {
            try recorder.writeCapture(to: URL(fileURLWithPath: notes.path))
        } catch {
            notes.phase = .failed
            log("notes: the capture couldn't be written: \(error.localizedDescription)", .error)
            return
        }
        runNotes(notes)
    }

    /// Deletes the capture of a song from another app and the stems separated from it.
    private func deleteCapture(_ path: String) {
        guard path.hasPrefix(Self.captureURL("").deletingLastPathComponent().path) else { return }
        if let stems = StemsCache.url(for: path) { try? FileManager.default.removeItem(at: stems) }
        try? FileManager.default.removeItem(atPath: path)
    }

    private func downloadNotesModels() {
        MainActor.assumeIsolated { downloadNotesModelsOnMain() }
    }

    @MainActor private func downloadNotesModelsOnMain() {
        let downloads = [ModelDownload.stems, ModelDownload.dettato].filter { !$0.installed }
        model.notesPicking?.failed = false
        notesDownloads = []
        for download in downloads {
            download.$state.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.syncNotesDownloads(downloads) }.store(in: &notesDownloads)
            if download.state != .installing, !isDownloading(download) { download.start() }
        }
        log("notes: downloading \(downloads.map(\.name).joined(separator: " and "))")
        syncNotesDownloads(downloads)
    }

    @MainActor private func isDownloading(_ download: ModelDownload) -> Bool {
        if case .downloading = download.state { return true }
        return false
    }

    /// The picker's button shows the share of the bytes downloaded over both models, and transcribes once both are
    /// installed.
    @MainActor private func syncNotesDownloads(_ downloads: [ModelDownload]) {
        guard model.notesPicking != nil else {
            notesDownloads = []
            return
        }
        if downloads.contains(where: { $0.state == .failed }) {
            model.notesPicking?.downloading = nil
            model.notesPicking?.failed = true
            notesDownloads = []
            return
        }
        if downloads.allSatisfy({ $0.installed && $0.state == .idle }) {
            notesDownloads = []
            model.notesPicking?.downloading = nil
            model.notesPicking?.missing = nil
            log("notes: models installed", .notice)
            return startNotes()
        }
        let total = Double(downloads.map(\.size).reduce(0, +))
        let done = downloads.map { download -> Double in
            switch download.state {
            case let .downloading(fraction): Double(download.size) * fraction
            case .installing: Double(download.size)
            case .idle: download.installed ? Double(download.size) : 0
            case .failed: 0
            }
        }.reduce(0, +)
        model.notesPicking?.downloading = total > 0 ? min(1, done / total) : 0
    }

    /// Opens the notes window on a stem of the song in Muskey Player, with the notes from the cache or transcribed now.
    private func openNotes(path: String, track: NowPlaying.Track, stem: Stem, region: ClosedRange<Double>? = nil) {
        notesTask?.cancel()
        notesWork?.cancel()
        let title = track.title?.isEmpty == false ? track.title! : URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        let notes = NotesModel(path: path, title: title, artist: track.artist, stem: stem, duration: track.duration ?? 0)
        notes.key = songKey?.key
        notes.region = region
        if let grid = grids[path] { notes.setGrid(beats: grid.beats, bpm: grid.bpm) }
        wireNotes(notes)
        notesWindow.show(notes)
        // The window's play state can only be set once the window holds the notes.
        syncNotesPlaying()
        log("notes: \(stem.name.lowercased()) of \(title)" + Self.regionText(region))
        fillNotes(notes)
    }

    /// ", in the region loop from 12.0 s to 20.5 s" for the log, or nothing for the whole song.
    private static func regionText(_ region: ClosedRange<Double>?) -> String {
        region.map { String(format: ", in the region loop from %.1f s to %.1f s", $0.lowerBound, $0.upperBound) } ?? ""
    }

    /// Shows the notes from the cache, or transcribes them. The cache holds whole songs, and a region loop shows the
    /// part of them that it covers.
    private func fillNotes(_ notes: NotesModel) {
        guard let cached = NotesStore.load(path: notes.path, stem: notes.stem) else { return runNotes(notes) }
        if grids[notes.path] == nil { notes.setGrid(beats: cached.beats, bpm: cached.bpm) }
        let shown = notes.region.map { NotesPipeline.notes(cached.notes, in: $0) } ?? cached.notes
        if shown.count < notes.fewest { offerOtherStems(notes) }
        notes.finish(shown)
        log("notes: \(shown.count) notes from the cache" + Self.regionText(notes.region))
    }

    /// Opens the window's song on another stem, from the card of a stem that hardly plays.
    private func switchNotesStem(_ notes: NotesModel, to stem: Stem) {
        notesTask?.cancel()
        notesWork?.cancel()
        let next = NotesModel(path: notes.path, title: notes.title, artist: notes.artist, stem: stem, duration: notes.duration)
        next.key = notes.key
        next.region = notes.region
        if let grid = grids[notes.path] { next.setGrid(beats: grid.beats, bpm: grid.bpm) }
        wireNotes(next, song: notes.song)
        notesWindow.show(next)
        syncNotesPlaying()
        lastNotesStem = stem
        log("notes: the \(stem.name.lowercased()) instead of the \(notes.stem.name.lowercased())")
        fillNotes(next)
    }

    /// The other stems that play in the song, the most present first, for a stem that hardly plays. Until the stems of
    /// the song are measured, and when none of the others plays either, every other stem is offered.
    private func offerOtherStems(_ notes: NotesModel, activity: StemActivity? = nil) {
        let others = notesStems.filter { $0 != notes.stem }
        if let activity = activity?.shares {
            let playing = others.filter { (activity[$0] ?? 0) >= NotesPipeline.quiet }.sorted { (activity[$0] ?? 0) > (activity[$1] ?? 0) }
            notes.otherStems = playing.isEmpty ? others : playing
            return
        }
        notes.otherStems = others
        guard let cache = StemsCache.open(for: notes.path) else { return }
        Task { @MainActor [weak self, weak notes] in
            let activity = await Task.detached(priority: .userInitiated) { NotesPipeline.activity(cache) }.value
            guard let self, let notes else { return }
            offerOtherStems(notes, activity: activity)
        }
    }

    /// The window's actions go to the song, and the pitch change, the loop and the play state come back from it. A
    /// song from another app (`song`) is the window's while that app plays it.
    private func wireNotes(_ notes: NotesModel, song: [String?]? = nil) {
        notes.song = song
        notes.now = { [weak self, weak notes] in
            guard let self, let notes else { return nil }
            if let song {
                guard nowPlaying.track?.song == song else { return nil }
            } else {
                guard playsInFilePlayer, filePlayer.current?.path == notes.path else { return nil }
            }
            return nowPlaying.track?.position(at: Date())
        }
        notes.onSeek = { [weak self] seconds in self?.seek(to: seconds, flash: "") }
        notes.onLoop = { [weak self] start, end in self?.setNotesLoop(start, end) }
        notes.onPlayPause = { [weak self] in self?.playPause() }
        // The window shows the new key itself, so the HUD stays closed and the window keeps the keyboard.
        notes.onTranspose = { [weak self] step in
            guard let self, model.pending == nil else { return }
            setShift(model.shift + step)
        }
        notes.onRetry = { [weak self, weak notes] in
            guard let notes else { return }
            self?.runNotes(notes)
        }
        notes.onTranscribeAnyway = { [weak self, weak notes] in
            guard let notes, notes.phase == .quiet else { return }
            notes.forced = true
            self?.log("notes: transcribe anyway")
            self?.runNotes(notes)
        }
        notes.onPickStem = { [weak self, weak notes] stem in
            guard let notes else { return }
            self?.switchNotesStem(notes, to: stem)
        }
        notes.onClose = { [weak self] in self?.notesWindow.close() }
        notes.onSave = { [weak self, weak notes] format in
            guard let self, let notes else { return }
            notesWindow.save(format, score: notes.fullScore, title: notes.title)
        }
        notes.onCopyTab = { [weak self, weak notes] in
            guard let notes else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(notes.fullScore.textTab, forType: .string)
            self?.log("notes: text tab copied")
        }
        notes.onTurnPage = { [weak self] in self?.notesWindow.turnPage() }
        // A held R loops the whole song, unless the press that started the hold cleared a loop of the whole song.
        notesWindow.onLoopKey = { [weak self] snapping in
            guard let self else { return }
            notesSongLooped = model.loop.map { loop in self.nowPlaying.track?.duration.map { loop.coversSong($0) } ?? false } ?? false
            pressLoop(snapping: snapping)
        }
        notesWindow.onSongLoopKey = { [weak self] in self?.toggleSongLoop() }
        notesWindow.onLoopHold = { [weak self] in
            guard let self, !notesSongLooped else { return }
            toggleSongLoop()
        }
        notesWindow.onClosed = { [weak self] in self?.notesClosed() }
        notesSinks = []
        model.$shift.sink { [weak notes] in notes?.shift = $0 }.store(in: &notesSinks)
        model.$capo.sink { [weak notes] in notes?.capo = $0 }.store(in: &notesSinks)
        // The HUD shows a change of speed only for a song whose speed Muskey can change, and so does the notes window.
        model.$speed.combineLatest(model.$speedAdjustable).sink { [weak notes] speed, adjustable in
            notes?.speed = adjustable ? speed : 1
            notes?.speedAdjustable = adjustable
        }
        .store(in: &notesSinks)
        model.$fastestSpeed.sink { [weak notes] in notes?.fastestSpeed = $0 }.store(in: &notesSinks)
        model.$relative.sink { [weak notes] in notes?.relative = $0 }.store(in: &notesSinks)
        model.$relativeKeys.sink { [weak notes] in notes?.relativeKeys = $0 }.store(in: &notesSinks)
        notes.onCapo = { [weak self] step in
            guard let self else { return }
            setCapo(model.capo + step)
        }
        // The key and the tempo of the status bar change the song as the HUD's key row and tempo pill do, with the HUD
        // closed, so the window keeps the keyboard.
        notes.onPickKey = { [weak self] shift, relative in
            guard let self, model.pending == nil else { return }
            if Self.logKeys { log("notes: key picked, \(Shift.text(shift))\(relative ? " in the other mode" : "")", .debug) }
            setShift(shift, relative: relative)
        }
        notes.onSpeedStep = { [weak self] step in self?.changeSpeed(by: step) }
        notes.onSpeed = { [weak self] speed in
            guard let self else { return }
            playSpeed(min(max(speed, 0.5), fastestSpeed))
        }
        model.$loop.sink { [weak notes] in notes?.loop = $0 }.store(in: &notesSinks)
    }

    /// The notes window takes the play state from the player's reports, because the HUD's state only changes while the
    /// HUD shows. A play or pause that Space asked for shows at once, and reports against it are ignored until the
    /// player takes it or 1.5 seconds pass, as in the HUD.
    private func syncNotesPlaying() {
        guard let notes = notesWindow.model else { return }
        let playing = notes.now() != nil && (playGuess?.playing ?? (nowPlaying.track?.playing == true))
        if notes.playing != playing { notes.playing = playing }
        // The line only draws on the frames of a playing song, so a seek while paused draws it again where it moved.
        if !playing, let time = notes.now(), abs(time - notes.pausedAt) > 0.005 { notes.pausedAt = time }
    }

    /// A drag across the notes: the region loop from one beat to another.
    private func setNotesLoop(_ start: Double, _ end: Double) {
        guard end > start + 0.25 else { return }
        loopSnap?.cancel()
        model.loop = LoopRegion(start: max(0, start), end: end, startPress: nil)
        loopSong = nowPlaying.track?.song
        log(String(format: "region loop from the notes: %.2f s to %.2f s", start, end))
        applyLoop()
    }

    private func notesClosed() {
        notesTask?.cancel()
        notesWork?.cancel()
        notesTask = nil
        notesWork = nil
        notesSinks = []
        notesStemsPath = nil
        stemsCache.progress = { _ in }
        // A separation that only the notes needed stops with them. The stems of the HUD keep theirs.
        if let building = stemsCache.path, !(model.stemsEngaged && playsInFilePlayer && building == filePlayer.current?.path) {
            stemsCache.cancel()
            log("notes: the separation stopped")
        }
        stopLiveCapture()
        clearCaptures()
        log("notes: closed")
    }

    /// Deletes the captures of songs from other apps, except the one that the notes window transcribes now.
    private func clearCaptures() {
        let folder = Self.captureURL("").deletingLastPathComponent()
        let kept = notesWindow.model?.path
        for url in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where url.path != kept {
            deleteCapture(url.path)
        }
    }

    /// Finds the beats if they aren't known yet, separates the stems if the cache doesn't have them, and transcribes
    /// the stem off the main thread. The window shows the notes once they are all found, and one bar for the steps
    /// before that.
    private func runNotes(_ notes: NotesModel) {
        notesTask?.cancel()
        notesWork?.cancel()
        let path = notes.path, stem = notes.stem
        stemsCacheFailed.remove(path)
        let steps = (grids[path] == nil ? [NotesStep.beats] : []) + (StemsCache.open(for: path) == nil ? [.stems] : []) + [.notes]
        // After a capture, the capture stays in the steps row, ticked.
        if notes.steps.first == .capture { notes.carryOn(steps) } else { notes.begin(steps) }
        if Self.logKeys {
            // The bar and the time left once a second, for testing that the bar only goes forward.
            Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self, weak notes] timer in
                guard let self, let notes, case let .working(step, _) = notes.phase else { return timer.invalidate() }
                let now = Date()
                log(String(format: "notes progress: %@ %.1f%%, %@", step.name, notes.progress(at: now) * 100,
                           notes.secondsLeft(at: now).map { String(format: "%.0f s left", $0) } ?? "no estimate"), .debug)
            }
        }
        notesTask = Task { @MainActor [weak self, weak notes] in
            guard let self, let notes else { return }
            let url = URL(fileURLWithPath: path)
            let song = notes.duration > 0 ? notes.duration : await ChordDetector.duration(url)
            if grids[path] == nil {
                let started = Date()
                let grid = await Task.detached(priority: .utility) { await ChordDetector.analyse(url, duration: song) }.value
                guard !Task.isCancelled else { return }
                if let grid {
                    grids[path] = grid
                    fitChords()
                    NotesTiming.learn(.beats, seconds: Date().timeIntervalSince(started), song: song)
                }
            }
            if let grid = grids[path] { notes.setGrid(beats: grid.beats, bpm: grid.bpm) }
            guard let cache = await notesStems(path, notes: notes, song: song) else {
                if !Task.isCancelled {
                    notes.phase = .failed
                    log("notes: the stems couldn't be separated", .error)
                }
                return
            }
            // A stem that hardly plays waits for Transcribe Anyway or another stem, which the card offers. A region loop
            // counts only its own music.
            let region = notes.region
            let activity = await Task.detached(priority: .userInitiated) { NotesPipeline.activity(cache, range: region) }.value
            guard !Task.isCancelled else { return }
            let share = activity.shares[stem] ?? 0
            log(String(format: "notes: the %@ plays in %.0f%% of the %.0f s of music", stem.name.lowercased(), share * 100, activity.seconds) + Self.regionText(region))
            offerOtherStems(notes, activity: activity)
            if share < NotesPipeline.quiet, !notes.forced {
                notes.phase = .quiet
                return
            }
            notes.phase = .working(.notes, 0)
            let started = Date()
            let stopHere = StopFlag()
            notes.onStopHere = { [weak self] in
                stopHere.set()
                self?.log("notes: stop here")
            }
            // A region loop is transcribed with a little of the song around it, and its notes are moved to the song's time.
            let heard = region.map { max(0, $0.lowerBound - NotesPipeline.regionContext) ... min(song > 0 ? song : .infinity, $0.upperBound + NotesPipeline.regionContext) }
            let offset = heard?.lowerBound ?? 0
            let moved = { (found: [TranscribedNote]) -> [TranscribedNote] in
                guard let region else { return found }
                let shifted = found.map { TranscribedNote(start: $0.start + offset, end: $0.end + offset, pitch: $0.pitch, program: $0.program, drum: $0.drum) }
                return NotesPipeline.notes(shifted, in: region)
            }
            let work = Task.detached(priority: .userInitiated) { () throws -> [TranscribedNote] in
                let audio = Dettato.resample(NotesPipeline.stemSamples(cache, stem: stem, range: heard), from: StemsCache.rate)
                return try Dettato.transcribe(audio, program: stem.program, progress: { fraction in
                    // The notes are decoded from the maps after the last window, so the windows fill most of the step.
                    Task { @MainActor in
                        if notes.phase.step == .notes { notes.phase = .working(.notes, fraction * 0.96) }
                    }
                }, stop: { stopHere.isSet })
            }
            notesWork = work
            do {
                let found = moved(try await work.value)
                guard !Task.isCancelled else { return }
                notes.finish(found)
                if notes.phase == .empty { log("notes: \(found.count) notes are too few to show") }
                // The cache holds whole songs, so the notes of a region loop aren't kept.
                if region == nil { NotesStore.save(notes.fixture, path: path, stem: stem) }
                // Without notes, the capture stays for another stem until the window closes.
                if notes.phase == .ready { deleteCapture(path) }
                NotesTiming.learn(.notes, seconds: Date().timeIntervalSince(started), song: heard.map { $0.upperBound - $0.lowerBound } ?? song)
                log(String(format: "notes: %d notes of the %@ in %.1f s", found.count, stem.name.lowercased(), Date().timeIntervalSince(started)) + Self.regionText(region))
            } catch let stopped as Dettato.Stopped {
                // The notes so far show, and the bars after them stay faint. They aren't kept in the cache, which holds
                // whole transcriptions, and the capture of a song from another app stays for the rest until the window
                // closes.
                guard !Task.isCancelled else { return }
                notes.transcribedUntil = stopped.until + offset
                notes.finish(moved(stopped.notes))
                log(String(format: "notes: stopped at %.1f s with %d notes of the %@", stopped.until + offset, notes.notes.count, stem.name.lowercased()))
            } catch is CancellationError {
                log("notes: transcription stopped")
            } catch {
                notes.phase = .failed
                log("notes: transcription failed: \(error.localizedDescription)", .error)
            }
        }
    }

    /// The stems of the whole song from the cache, separating them first with the separation that the stems of Muskey
    /// Player use. A separation that ran from its start times the step for the next estimate. On the main thread, since
    /// it sets the window's progress: an async method of the app delegate runs off it otherwise, and a progress set from
    /// another thread locked the window and the main thread against each other.
    @MainActor private func notesStems(_ path: String, notes: NotesModel, song: Double) async -> StemsCache? {
        if let cache = StemsCache.open(for: path) { return cache }
        // A separation that already runs for the stems of the HUD starts the step where it is.
        notes.phase = .working(.stems, stemsCache.path == path ? stemsCache.fraction : 0)
        notesStemsPath = path
        let started = Date()
        var from: Double?
        stemsCache.progress = { [weak notes] fraction in
            if from == nil { from = fraction }
            if notes?.phase.step == .stems { notes?.phase = .working(.stems, fraction) }
        }
        defer {
            notesStemsPath = nil
            stemsCache.progress = { _ in }
        }
        // A song of an hour separates in well under half an hour.
        for _ in 0 ..< 1800 {
            if stemsCache.path != path, !stemsCacheFailed.contains(path) { stemsCache.start(path) }
            try? await Task.sleep(for: .seconds(1))
            if Task.isCancelled { return nil }
            if let cache = StemsCache.open(for: path) {
                if (from ?? 1) < 0.05 { NotesTiming.learn(.stems, seconds: Date().timeIntervalSince(started), song: song) }
                return cache
            }
            if stemsCacheFailed.contains(path) { return nil }
        }
        log("notes: the stems weren't separated after 30 minutes", .error)
        return nil
    }

    // MARK: Mini player

    /// What ⌘M folded into the mini player: the library or the HUD. The mini player shows then, also with Settings
    /// having it off, until the library or the HUD opens again.
    private enum Folded { case library, hud }
    private var miniFolded: Folded?

    /// ⌘M, the yellow button and Window > Minimize: the library or the HUD folds into the mini player, and the song
    /// plays on. The library opens again from the Dock and with ⌘L, and the HUD with the hotkey.
    private func minimizeToMini(fromLibrary: Bool) {
        MainActor.assumeIsolated {
            guard model.track?.title?.isEmpty == false else {
                log("mini player: no song to show, \(fromLibrary ? "the library closes" : "the HUD closes")")
                return fromLibrary ? closeLibrary() : closeHUD()
            }
            miniFolded = fromLibrary || libraryWindow?.isVisible == true ? .library : .hud
            log("mini player: the \(miniFolded == .library ? "library" : "HUD") folded into it")
            if let window = libraryWindow, window.isVisible {
                // The library hides without closing, and its HUD with it, and the HUD takes nothing along.
                if panel.docked {
                    panel.detach(home: false)
                    panel.orderOut(nil)
                    window.fitHUD(nil, animated: false)
                    // A HUD that showed the sources without a listen counted as shown in the hidden library, and the
                    // mini player hid at the next song, as it does while the HUD shows.
                    if model.mic == nil, model.saving == nil, state != .idle || model.shown { dismiss() }
                }
                PresetSheet.shared.close(refocus: false)
                window.orderOut(nil)
                model.library.closed()
            } else if model.shown {
                closeHUD()
            }
            syncMini()
            DispatchQueue.main.async { [weak self] in self?.refreshDockIcon() }
        }
    }

    /// The mini player floats while Settings has it on, or while ⌘M folded the library or the HUD into it, and a player
    /// names a song. It hides while the library or the HUD shows, which show the song already.
    private func syncMini() {
        let covered = libraryWindow?.isVisible == true || model.shown && !panel.headless
        let wanted = (prefs.miniPlayer || miniFolded != nil) && model.track?.title?.isEmpty == false && !covered
        if mini.key != currentKey { mini.key = currentKey }
        if wanted {
            miniPanel.show()
        } else if miniPanel.isVisible {
            let reason = libraryWindow?.isVisible == true ? "the library shows" : covered ? "the HUD shows"
                : model.track?.title?.isEmpty != false ? "no song is named" : "Settings has it off"
            log("mini player: hidden, \(reason)")
            miniPanel.hide()
        }
        refreshStatus()
    }

    /// Mini Player in the ⋯ menu and in the menu bar menu.
    @objc private func toggleMiniPlayer() {
        // A mini player that ⌘M folded hides, whatever Settings says.
        if miniFolded != nil, !prefs.miniPlayer { return hideMiniPlayer() }
        prefs.miniPlayer.toggle()
        log(prefs.miniPlayer ? "mini player on" : "mini player off")
        if prefs.miniPlayer, model.track?.title?.isEmpty != false { log("the mini player shows once a song plays") }
    }

    private var miniKeys: [HotKey] = []

    /// Escape or Delete over the mini player, and Hide Mini Player in its menu.
    private func hideMiniPlayer() {
        if miniFolded != nil {
            miniFolded = nil
            log("mini player: the folded library or HUD stays closed")
            syncMini()
        }
        guard prefs.miniPlayer else { return }
        prefs.miniPlayer = false
        log("mini player off")
    }

    /// The keys that work over the mini player: Space, N and P, the arrows that seek, and Escape and Delete, which hide it.
    private func updateMiniKeys() {
        miniKeys = []
        // Text typed in Open URL or Jump to with the pointer on the mini player goes to the field.
        guard miniPanel.hovering, !dialogOpen else { return }
        var keys: [(Int, () -> Void)] = [
            (kVK_Space, { [weak self] in self?.playPause() }),
            (kVK_ANSI_N, { [weak self] in self?.skip(1) }),
            (kVK_ANSI_P, { [weak self] in self?.skip(-1) }),
            (kVK_Escape, { [weak self] in self?.hideMiniPlayer() }),
            (kVK_Delete, { [weak self] in self?.hideMiniPlayer() }),
        ]
        if model.seekable {
            keys += [(kVK_LeftArrow, { [weak self] in self?.seek(by: -5) }), (kVK_RightArrow, { [weak self] in self?.seek(by: 5) })]
        }
        miniKeys = keys.compactMap { code, action in try? HotKey(keyCode: code, modifiers: 0, action: action) }
    }

    // MARK: Queue

    /// Adds files or links to the queue: dropped on Add to Queue, pasted with ⇧⌘V, or picked with Add Files to Queue…
    /// and Add URL to Queue…. With `next`, they play right after the song that plays.
    private func add(_ urls: [URL], next: Bool) {
        guard !model.otherPlayer else { return open(urls) }
        withFolders(urls) { [self] urls, folders in
            raisesHUD = true
            // Songs added to an empty player start to play.
            if !filePlayer.hasSong { openedByPerson = true }
            filePlayer.add(urls, next: next, folders: folders)
            raisesHUD = false
        }
    }

    /// The queue changed in Muskey Player, so the HUD shows it, and the songs that have no key yet get one.
    private func syncQueue() {
        let queue = filePlayer.queue
        if model.queue != queue { model.queue = queue }
        if model.queueCurrent != filePlayer.currentID { model.queueCurrent = filePlayer.currentID }
        let ids = Set(queue.map(\.id))
        if !model.queueSelection.isSubset(of: ids) { model.queueSelection.formIntersection(ids) }
        analyseQueue()
        findAlbum()
    }

    /// The song of the queue whose key and tempo are looked for, one song at a time so a long queue never takes more
    /// than one core.
    private var queueAnalysis: UUID?

    /// Finds the key and the tempo of the next song in the queue that has neither: the key that Muskey remembers for the
    /// song, or else a listen of 30 seconds of its file, which takes a fraction of a second.
    private func analyseQueue() {
        guard queueAnalysis == nil,
              let item = filePlayer.queue.first(where: { !$0.analysed && $0.read && $0.file != nil }), let file = item.file
        else { return }
        let song: [String?] = [item.title, item.artist, item.album]
        if prefs.rememberKeys, let key = keyCache.key(for: song) {
            // On the next turn of the run loop, so a long queue of remembered songs doesn't nest a call for each one.
            queueAnalysis = item.id
            let bpm = keyCache.bpm(for: song)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                queueAnalysis = nil
                filePlayer.setAnalysis(item.id, key: key, bpm: bpm)
            }
            return
        }
        queueAnalysis = item.id
        let duration = item.duration
        Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .utility) { await QueueItem.analyse(file, duration: duration) }.value
            guard let self else { return }
            queueAnalysis = nil
            if Self.logKeys { log("queue: \(item.title) in \(result.key?.name ?? "no key")\(result.bpm.map { String(format: " at %.0f BPM", $0) } ?? "")", .debug) }
            filePlayer.setAnalysis(item.id, key: result.key, bpm: result.bpm)
        }
    }

    /// The song that plays takes the key and the tempo of the HUD's listen, which heard more of it than the short
    /// listen of the queue.
    private func syncQueueRow() {
        // Now Playing names the new song a moment after Muskey Player starts it, so the key has to belong to this song.
        guard let id = filePlayer.currentID, let item = filePlayer.queue.first(where: { $0.id == id }), item.read,
              let found = songKey, found.song == nil || found.song == model.track?.song, model.track?.title == item.title
        else { return }
        let key = found.key
        let bpm = model.tempo.flatMap { $0.song == nil || $0.song == model.track?.song ? $0.bpm : nil }
        guard item.key != key || (bpm != nil && item.bpm != bpm) else { return }
        filePlayer.setAnalysis(id, key: key, bpm: bpm)
    }

    /// A double click or Return in the queue plays the song.
    private func playFromQueue(_ id: UUID) {
        log("playing a song of the queue")
        openedByPerson = true
        filePlayer.play(id)
    }

    /// Plays a song of the queue as one that a person picked, as `open` plays one: from the back of a turned cover while
    /// its album plays shuffled, so the shuffle goes on after it.
    private func playQueued(_ id: UUID) {
        openingInBackground = false
        raisesHUD = true
        openedByPerson = true
        keptSkipped = false
        filePlayer.play(id)
        raisesHUD = false
    }

    /// Shuffles what Muskey Player plays from the song that plays: that song plays on, and the other songs of the queue
    /// follow it in a new smart shuffle (`SmartShuffle`), with songs played lately towards the end. The songs of
    /// `album` are known by the album's tags, as Shuffle in its menu knows them. False while Muskey Player plays no list
    /// of two songs or more.
    @discardableResult
    private func reshuffleQueue(album: MacAlbum? = nil) -> Bool {
        let queue = filePlayer.queue
        guard filePlayer.hasSong, let current = filePlayer.currentID, queue.count > 1 else { return false }
        let path = { (url: URL) in url.isFileURL ? url.standardizedFileURL.path : url.absoluteString }
        let ids = Dictionary(queue.map { (path($0.url), $0.id.uuidString) }, uniquingKeysWith: { a, _ in a })
        let recent = RecentSongs.load().compactMap { ids[path($0.url)] }
        let songs = Dictionary((album?.songs ?? []).map { (path($0.url), $0) }, uniquingKeysWith: { a, _ in a })
        // Shuffle of a preset makes a new queue of it, as playing it again does.
        if album == nil, let preset = MainActor.assumeIsolated({ presetNow }) { return MainActor.assumeIsolated { playPreset(preset, after: filePlayer.current?.path) } == nil }
        let items = queue.map { item -> SmartShuffle.Item in
            let key: DetectedKey?, bpm: Double?, artist: String, from: String
            if let album, let song = songs[path(item.url)] {
                let name = song.keyName ?? [song.title, album.artist, album.title]
                (key, bpm, artist, from) = (knownKey(for: name)?.key, keyCache.bpm(for: name).map { $0 * bpmScale(of: name) }, album.artist, album.title)
            } else {
                let name: [String?] = [item.title, item.artist, item.album]
                (key, bpm) = (item.key ?? knownKey(for: name)?.key, (item.bpm ?? keyCache.bpm(for: name)).map { $0 * bpmScale(of: name) })
                (artist, from) = (item.artist ?? "", item.album ?? "")
            }
            let sound = MainActor.assumeIsolated { LibraryPresets.shared.item(path(item.url)) }
            // Keep key brings every song to one key.
            return SmartShuffle.Item(id: item.id.uuidString, artist: artist, album: from,
                                     key: keptKey != nil ? nil : key.map { ($0.pitchClass, $0.minor) } ?? sound?.key,
                                     bpm: bpm ?? sound?.bpm, sound: sound?.sound)
        }
        let order = SmartShuffle.order(items, first: current.uuidString, recent: recent).compactMap(UUID.init(uuidString:))
        filePlayer.reorder(order)
        return true
    }

    /// The web remote's long press on the record: what Muskey Player plays is shuffled from the song that plays.
    @MainActor private func remoteShuffle() -> String? {
        guard playsInFilePlayer, filePlayer.queue.count > 1, reshuffleQueue() else { return "Muskey Player isn't playing a list of songs" }
        log("remote: shuffled the \(filePlayer.queue.count) songs of the queue from the song that plays")
        return nil
    }

    private func removeFromQueue(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        log("removing \(ids.count) song\(ids.count == 1 ? "" : "s") from the queue")
        filePlayer.remove(ids)
        model.queueSelection.subtract(ids)
    }

    /// Q: the record turns over to the queue, and back.
    private func toggleQueue() {
        // Over the album, Q turns the record back, as Escape does.
        if model.albumShown { return closeBack() }
        guard model.queueShown || !model.otherPlayer else { return }
        if !model.picking, model.shown { pickKey() }
        // Q turns the record over sideways, and back the way it turned over, after a swipe too.
        if !model.queueShown {
            model.turn.axis = .sideways
            model.backSide = .queue
        }
        model.queueShown.toggle()
        log(model.queueShown ? "queue shown" : "queue hidden")
        updateHoverKeys()
    }

    /// The arrows in the queue: the next or the previous song is selected, and Shift adds it to the selection.
    private func stepQueueSelection(_ direction: Int, extending: Bool) {
        let ids = model.queue.map(\.id)
        guard !ids.isEmpty else { return }
        let selected = ids.indices.filter { model.queueSelection.contains(ids[$0]) }
        guard let from = direction > 0 ? selected.last : selected.first else {
            // Nothing selected yet: the song that plays, or the first song.
            model.queueSelection = [model.queueCurrent.flatMap { ids.contains($0) ? $0 : nil } ?? ids[0]]
            return
        }
        let target = ids[max(0, min(ids.count - 1, from + direction))]
        if extending { model.queueSelection.insert(target) } else { model.queueSelection = [target] }
    }

    /// Keys while the queue shows. Space, N and P still play, pause and skip, and the other keys, which change what
    /// the queue hides, do nothing. Returns false for the keys that go on to the usual handling.
    private func handleQueueKey(_ code: Int, shift: Bool) -> Bool {
        switch code {
        case kVK_ANSI_Q, kVK_Escape: toggleQueue()
        case kVK_UpArrow, kVK_DownArrow: stepQueueSelection(code == kVK_DownArrow ? 1 : -1, extending: shift)
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if let id = model.queue.first(where: { model.queueSelection.contains($0.id) })?.id { playFromQueue(id) }
        case kVK_Delete, kVK_ForwardDelete: removeFromQueue(model.queueSelection)
        case kVK_Space, kVK_ANSI_N, kVK_ANSI_P: return false
        default: break
        }
        return true
    }

    /// Add URL to Queue… opens the same bar as Open URL…, and the link it takes is added instead of played.
    private var addingLocation = false

    @objc private func addFiles() {
        guard !model.otherPlayer else { return openFile() }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .movie]
        panel.allowsMultipleSelection = true
        // A folder of an album, an artist or a playlist opens as all of its songs.
        panel.canChooseDirectories = true
        panel.prompt = "Add to Queue"
        showInFront(panel) { [weak self] chosen in
            if chosen { self?.add(panel.urls, next: false) }
        }
    }

    @objc private func addLocation() {
        guard !model.otherPlayer else { return openLocation() }
        addingLocation = true
        dialogOpen = true
        locationPanel.show()
    }

    /// ⇧⌘V: adds the files or the link on the clipboard to the queue. Returns false when the clipboard holds neither.
    @discardableResult @objc private func addCopied() -> Bool {
        let urls = Self.pastedURLs()
        guard !urls.isEmpty else { return false }
        add(urls, next: false)
        return true
    }

    @objc private func toggleQueueFromMenu() { toggleQueue() }
    @objc private func toggleWaveformFromMenu() { toggleWaveform() }
    @objc private func toggleLayoutFromMenu() { toggleLayout() }
    @objc private func notesFromMenu() { toggleNotesPicker() }
    @objc private func karaokeFromMenu() { toggleKaraoke() }
    @objc private func lanesFromMenu() { toggleWaveformLanes() }
    @objc private func loopFromMenu() { pressLoop(snapping: true) }
    @objc private func songLoopFromMenu() { toggleSongLoop() }
    @objc private func zoomInFromMenu() { zoomWaveform(1.5) }
    @objc private func zoomOutFromMenu() { zoomWaveform(1 / 1.5) }
    @objc private func wholeSongFromMenu() { zoomWaveform(0) }
    @objc private func resetFromMenu() { resetAll() }
    @objc private func pasteFromMenu() { pasteSongs() }
    @objc private func homeFromMenu() { panel.returnHome() }

    /// The ⋯ button in the corner of the HUD: every action that has a key and no button in the HUD, so each one can be
    /// found, with its key beside it.
    @objc private func jumpFromMenu() { toggleJump() }

    private func showMoreMenu() {
        if !model.picking, model.shown { pickKey() }
        let menu = NSMenu()
        func item(_ title: String, _ action: Selector, key: String = "", modifiers: NSEvent.ModifierFlags = [], on: Bool = false, enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: enabled ? action : nil, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = self
            item.state = on ? .on : .off
            menu.addItem(item)
        }
        let keyed = model.key != nil
        let hasSong = nowPlaying.track?.title?.isEmpty == false
        // The queue belongs to Muskey Player, so a song from another app has none.
        if !model.otherPlayer {
            item("Queue", #selector(toggleQueueFromMenu), key: "q", on: model.queueShown)
            item("Add Files to Queue…", #selector(addFiles), key: "o", modifiers: [.command, .shift])
            item("Add URL to Queue…", #selector(addLocation), key: "u", modifiers: [.command, .shift])
            item("Add Copied Songs", #selector(addCopied), key: "v", modifiers: [.command, .shift], enabled: !Self.pastedURLs().isEmpty)
            menu.addItem(.separator())
        }
        if hasSong {
            if !model.lyricsFocus { item("Transcribe Notes…", #selector(notesFromMenu), key: "t", on: model.notesPicking != nil) }
            if keyed { item("Karaoke", #selector(karaokeFromMenu), key: "k", modifiers: .command, on: model.lyricsFocus) }
            if let verdict = model.blendVerdict {
                item("Like", #selector(likeFromMenu), key: "y", on: verdict.kind == .liked)
                item("Dislike", #selector(dislikeFromMenu), key: "x", on: verdict.kind == .excluded)
            }
            let playing = nowPlayingSubjects()
            let places = MainActor.assumeIsolated { libraryPlaces(playing, file: playingFile) }
            if let openIn = OutLinkMenu.item(playing, places: places) { menu.addItem(openIn) }
            menu.addItem(.separator())
        }
        item("Waveform", #selector(toggleWaveformFromMenu), key: "w", on: model.waveformShown)
        if keyed, model.waveformShown, model.waveformStyle == .ribbon {
            item("One Waveform per Instrument", #selector(lanesFromMenu), key: "w", modifiers: .option, on: model.wave.lanes, enabled: lanesAvailable || model.stemsAvailable)
        }
        if model.seekable || model.loop != nil {
            let title = model.loop == nil ? "Start Region Loop" : model.loop?.end == nil ? "End Region Loop" : "Clear Region Loop"
            item(title, #selector(loopFromMenu), key: "r", enabled: model.loop != nil || model.playing)
            item("Loop Song", #selector(songLoopFromMenu), key: "r", modifiers: .option, on: model.loop?.coversSong(nowPlaying.track?.duration) == true)
        }
        if keyed, model.waveformShown, model.waveformStyle == .ribbon, model.wave.waveform != nil {
            item("Zoom In", #selector(zoomInFromMenu), key: "+", modifiers: .command)
            item("Zoom Out", #selector(zoomOutFromMenu), key: "-", modifiers: .command)
            item("Whole Song", #selector(wholeSongFromMenu), key: "0", modifiers: .command, enabled: model.wave.zoom > 1)
        }
        menu.addItem(.separator())
        item("Mini Player", #selector(toggleMiniPlayer), on: prefs.miniPlayer)
        item("Card Style", #selector(toggleLayoutFromMenu), key: "s", on: model.card)
        item("Center Window", #selector(homeFromMenu), key: "c", modifiers: [.command, .option])
        menu.addItem(.separator())
        item("Open File…", #selector(openFile), key: "o", modifiers: .command)
        item("Open URL…", #selector(openLocation), key: "u", modifiers: .command)
        item("Library", #selector(showAlbums), key: "l", modifiers: .command)
        item("Jump to…", #selector(jumpFromMenu), key: "j")
        item("Play Copied Songs", #selector(pasteFromMenu), key: "v", modifiers: .command, enabled: !Self.pastedURLs().isEmpty)
        if keyed {
            let changed = model.shift != 0 || currentSpeed != 1 || !model.stemsMuted.isEmpty || !model.stemVolumes.isEmpty
            item("Original Song", #selector(resetFromMenu), key: String(UnicodeScalar(UInt8(8))), modifiers: .command, enabled: changed)
        }
        if filePlayer.hasSong { item("Stop Playing", #selector(stopPlaying)) }
        menu.addItem(.separator())
        item("Settings…", #selector(showSettings), key: ",", modifiers: .command)
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    /// The song that plays, its album and its artist, for the Open in menus of the ⋯ menu and the mini player, with the
    /// page that a song of Muskey Player was downloaded from once its file was read.
    func nowPlayingSubjects() -> [LinkSubject] {
        guard let track = nowPlaying.track else { return [] }
        let file = playsInFilePlayer ? filePlayer.current?.path : nil
        let links = file.flatMap { SourceLinkFiles.shared.cached($0) }
        // A menu that opens before the file was read misses its link, which the next one has.
        if let file, links == nil { Task.detached(priority: .utility) { _ = await SourceLinkFiles.shared.read(file) } }
        return OpenIn.song(track.title, artist: track.artist, album: track.album, duration: track.duration, source: links?.song, albumSource: links?.album)
    }

    /// The previous or next song, from the buttons beside the record or a swipe over the HUD. The player gets the
    /// command that the media keys send, and the record shows the glyph at once.
    private func skip(_ direction: Int) {
        log(direction > 0 ? "next song" : "previous song")
        if playsInFilePlayer {
            // Muskey Player's Previous command starts a song over after 3 seconds, as the media keys expect in every
            // player. A swipe, the HUD's keys and the phone go to the previous song, and do nothing on the first one,
            // as Next does on the last one.
            guard direction > 0 ? filePlayer.hasNext : filePlayer.hasPrevious else { return }
            filePlayer.skip(direction)
        } else {
            nowPlaying.skip(direction)
        }
        guard model.shown, let track = nowPlaying.track, track.title?.isEmpty == false else { return }
        model.playFlash = PlayFlash(playing: model.playing, id: (model.playFlash?.id ?? 0) + 1, skip: direction)
    }

    private var scrollMonitor: Any?
    /// The fingers on the trackpad, followed through every scroll over the HUD, for the swipe that skips a song and the
    /// swipe that turns the record over.
    private var fingers = TrackpadSwipe()
    /// The swipe that goes on skipped a song already.
    private var swiped = false

    /// A two-finger swipe across the HUD skips to another song, once per swipe. The fingers moving right play the next
    /// song, and moving left play the previous one, the other way round with Natural swiping in Settings. Mostly
    /// vertical scrolls, like the lyrics', and a mouse wheel are left alone.
    private func swipe(_ step: TrackpadSwipe.Step) -> Bool {
        switch step {
        case .none: return false
        // The momentum after the fingers lift belongs to the swipe that skipped.
        case .momentum, .ended: return swiped
        case .undecided, .decided, .moved: break
        }
        let travel = fingers.travel.width
        if !swiped, abs(travel) > 60, abs(travel) > 2 * fingers.path.height {
            swiped = true
            if Self.logKeys { log(String(format: "swipe %.0f points", travel), .debug) }
            skip((travel > 0) != prefs.naturalSwipes ? 1 : -1)
        }
        return swiped
    }

    // MARK: Turning the record

    /// A swipe up and down that started on the record or on its back, from its first event until the fingers lift.
    private struct RecordSwipe {
        /// The swipe turns the record over to its back, or back to its front.
        let opening: Bool
        /// The swipe started over the list on the back, at one of its edges, and the list gets none of it until the
        /// fingers go a way that it can still scroll.
        var overList = false
        /// The list under the fingers can still scroll when they go up, and when they go down.
        var listScrollsUp = false
        var listScrollsDown = false
        /// The fingers go up, and the record turns that way.
        var up = false
        /// The fingers go a way that turns the record, and the record follows them.
        var turning = false
        /// The record has nothing on its back, so it gives a little under the fingers and comes back.
        var resists = false
    }

    private var recordSwipe: RecordSwipe?
    /// The events of a swipe that started over the list on the back at its edge, held back from the list until the
    /// swipe goes one way or the other. The list scrolls in a loop of its own once it gets the first event of a swipe,
    /// and the HUD sees none of the rest, so the list gets them only when the swipe doesn't turn the record.
    private var heldScrolls: [NSEvent] = []
    /// The time stamps of the held events that were given back to the list.
    private var givenBack: Set<TimeInterval> = []
    /// The last swipe turned the record, so the momentum after it moves nothing else.
    private var recordSwiped = false
    /// How far the fingers travel for a whole turn, in points.
    private static let turnTravel: CGFloat = 150

    /// A two-finger swipe up or down on the record turns it over to the queue of Muskey Player, or to the album of a
    /// song that plays alone, and a swipe either way on its back turns it back. The record follows the fingers, and
    /// once they lift it finishes the turn at their speed when it went 40% of the way or was flicked, and goes back
    /// otherwise. With nothing to show on its back, the record gives a little and comes back. Returns true for the
    /// events that the turn takes.
    private func turnRecord(_ event: NSEvent, _ step: TrackpadSwipe.Step) -> Bool {
        if TrackpadSwipe.phase(of: event) == .began {
            recordSwiped = false
            // A turn whose fingers lifted out of sight goes back to where it rests.
            if recordSwipe?.turning == true || model.turn.held != nil {
                model.turn.release = nil
                model.turn.held = nil
                model.heldBack = nil
            }
            recordSwipe = recordSwipeStart(event)
            heldScrolls = []
            if recordSwipe?.overList == true {
                heldScrolls = [event]
                return true
            }
        }
        switch step {
        case .none:
            return false
        case .undecided:
            guard !heldScrolls.isEmpty else { return false }
            heldScrolls.append(event)
            return true
        case .momentum:
            return recordSwiped
        case let .decided(axis):
            guard var swipe = recordSwipe else { return false }
            // Fingers up or down turn the record either way, unless the list on the back can still scroll that way.
            let up = fingers.travel.height < 0
            guard axis == .upDown, !(up ? swipe.listScrollsUp : swipe.listScrollsDown) else {
                recordSwipe = nil
                return giveBack(event)
            }
            heldScrolls = []
            swipe.up = up
            swipe.turning = true
            swipe.resists = swipe.opening && model.swipeSide == nil
            // The back shows past half the turn, before the fingers lift.
            if swipe.opening, let side = model.swipeSide { model.backSide = side }
            recordSwipe = swipe
            recordSwiped = true
            // Fingers up bring the bottom edge up as the record turns over, and as it turns back the edge that went
            // away comes back down, so a turn back with fingers up runs the other way.
            model.turn.rises = swipe.opening == up
            model.turn.axis = .upDown
            model.turn.release = nil
            model.recordHintsShown = false
            holdRecord(swipe)
            return true
        case .moved:
            guard let swipe = recordSwipe, swipe.turning else { return false }
            holdRecord(swipe)
            return true
        case .ended:
            defer {
                recordSwipe = nil
                heldScrolls = []
            }
            // A swipe too short to go either way scrolls nothing.
            if !heldScrolls.isEmpty { return true }
            guard let swipe = recordSwipe, swipe.turning else { return false }
            releaseRecord(swipe)
            return true
        }
    }

    /// The swipe that was held back from the list goes another way than the one that turns the record back, so the
    /// list gets its events, `event` last, at the front of the queue, in the order that they came.
    private func giveBack(_ event: NSEvent) -> Bool {
        guard !heldScrolls.isEmpty else { return false }
        let events = heldScrolls + [event]
        heldScrolls = []
        givenBack = Set(events.map(\.timestamp))
        for event in events.reversed() { NSApp.postEvent(event, atStart: true) }
        if Self.logKeys { log("record swipe on the back: \(events.count) scroll events given back to the list", .debug) }
        return true
    }

    /// The swipe that begins with `event` can turn the record: over to its back when it starts on the record, away
    /// from the time bar and the waveform, and back when it starts on the back's title, or on its list once the list
    /// can't scroll further the way that the fingers go.
    private func recordSwipeStart(_ event: NSEvent) -> RecordSwipe? {
        guard event.hasPreciseScrollingDeltas, model.shown, !model.lyricsFocus, model.notesPicking == nil, let point = hudPoint(event) else { return nil }
        if model.backShown {
            guard let frame = model.flipFrame, frame.union(model.backFrame ?? frame).contains(point) else { return nil }
            guard let list = scrollView(at: event) else {
                if Self.logKeys { log("record swipe on the back: over no list", .debug) }
                return RecordSwipe(opening: false)
            }
            // Fingers going up scroll the list towards its end with natural scrolling, and towards its start without it.
            let natural = event.isDirectionInvertedFromDevice
            let swipe = RecordSwipe(opening: false, overList: true, listScrollsUp: list.canScroll(towardsEnd: natural), listScrollsDown: list.canScroll(towardsEnd: !natural))
            if Self.logKeys {
                log(String(format: "record swipe on the back: over a list at %.0f of %.0f points, which scrolls %@", list.contentView.bounds.minY, list.documentView?.frame.height ?? 0,
                           swipe.listScrollsUp ? swipe.listScrollsDown ? "both ways" : "only with fingers up" : swipe.listScrollsDown ? "only with fingers down" : "neither way"), .debug)
            }
            return swipe.listScrollsUp && swipe.listScrollsDown ? nil : swipe
        }
        // The card's record is round, and the key ring around it takes its corners.
        let onRecord = model.card
            ? model.discFrame.map { hypot(point.x - $0.midX, point.y - $0.midY) <= $0.width / 2 } ?? false
            : model.flipFrame?.contains(point) ?? false
        guard onRecord, !model.scroll.frames.values.contains(where: { $0.frame.contains(point) }), !overSeekPlace(event), !overWaveform(event)
        else { return nil }
        return RecordSwipe(opening: true)
    }

    /// How far the fingers went the way that turns the record, from 0 to 1 of a whole turn.
    private func turnProgress(_ swipe: RecordSwipe) -> Double {
        let toward = Double(fingers.travel.height) * (swipe.up ? -1 : 1)
        if swipe.resists { return 0.1 * (1 - exp(-max(0, toward) / 80)) }
        return min(max(toward / Self.turnTravel, 0), 1)
    }

    private func holdRecord(_ swipe: RecordSwipe) {
        let progress = turnProgress(swipe)
        let held = swipe.opening ? progress : 1 - progress
        model.turn.held = held
        // The buttons in the corner make way for the back's title once it shows.
        if model.heldBack != (held > 0.5) { model.heldBack = held > 0.5 }
    }

    /// The fingers lifted: the record turns the rest of the way, or back to where it was, with a spring that starts at
    /// the fingers' speed.
    private func releaseRecord(_ swipe: RecordSwipe) {
        let progress = turnProgress(swipe)
        // The fingers' speed the way that turns the record, in points a second.
        let speed = Double(fingers.velocity.height) * (swipe.up ? -1 : 1)
        let done = !swipe.resists && (progress > 0.4 && speed > -300 || speed > 500)
        // A spring's starting speed is a share of the way that is left, each second.
        let left = done ? 1 - progress : progress
        let start = left > 0.01 ? min(max((done ? speed : -speed) / Self.turnTravel / left, 0), 12) : 0
        let turn = model.turn
        turn.releases += 1
        let release = turn.releases
        turn.release = .interpolatingSpring(duration: 0.3, bounce: 0, initialVelocity: start)
        if done, swipe.opening, let side = model.swipeSide { openBack(side) }
        if done, !swipe.opening { closeBack() }
        turn.held = nil
        model.heldBack = nil
        log(String(format: "record swipe %@: %.0f%% of the way at %.0f points a second", done ? (swipe.opening ? "turned it over" : "turned it back") : swipe.resists ? "found nothing on its back" : "let it go back",
                   progress * 100, speed))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, model.turn.releases == release else { return }
            model.turn.release = nil
        }
        // A record that went back to its front shows its hints again under a pointer that still rests on it.
        restOnRecord()
    }

    /// Where the pointer of `event` is, in the coordinates of the HUD's window from its top left.
    private func hudPoint(_ event: NSEvent) -> CGPoint? {
        guard let view = panel.contentView else { return nil }
        let local = view.convert(event.locationInWindow, from: nil)
        return CGPoint(x: local.x, y: view.isFlipped ? local.y : view.bounds.height - local.y)
    }

    /// The scroll view under the pointer of `event`, like the list of the queue. The views are searched by their
    /// frames, since a hit test of the HUD's SwiftUI view can stop at the hosting view.
    private func scrollView(at event: NSEvent) -> NSScrollView? {
        guard let view = panel.contentView else { return nil }
        func search(_ view: NSView) -> NSScrollView? {
            guard !view.isHidden, view.alphaValue > 0 else { return nil }
            for child in view.subviews.reversed() {
                if let found = search(child) { return found }
            }
            guard let scroll = view as? NSScrollView, scroll.convert(scroll.bounds, to: nil).contains(event.locationInWindow) else { return nil }
            return scroll
        }
        return search(view)
    }

    /// The record turns over to the queue or the album, after a swipe up.
    private func openBack(_ side: RecordBackSide) {
        if !model.picking, model.shown { pickKey() }
        model.backSide = side
        switch side {
        case .queue:
            model.queueShown = true
        case .album:
            model.albumSelection = model.album.flatMap { album in album.songs.first { $0.url == album.file }?.id }
            model.albumShown = true
        }
        log("\(side.rawValue) shown")
        updateHoverKeys()
        restOnRecord()
    }

    /// The record turns back to its front, from the queue, the album or the recents.
    private func closeBack() {
        if model.queueShown {
            model.queueShown = false
            log("queue hidden")
        }
        if model.albumShown {
            model.albumShown = false
            log("album hidden")
        }
        if model.recentsFlipped {
            model.recentsShown = false
            log("recents hidden")
        }
        updateHoverKeys()
        restOnRecord()
    }

    private var recordRest: DispatchWorkItem?

    /// The record's gestures and keys take the place of the hints once the pointer rests on the record for a moment,
    /// so that a pointer on its way past leaves the hints alone, and go as soon as it leaves.
    private func restOnRecord() {
        recordRest?.cancel()
        func over() -> Bool {
            (model.card ? model.overDisc : model.overRecord) && !model.backShown && !model.lyricsFocus && model.turn.held == nil
        }
        guard over() else {
            if model.recordHintsShown { model.recordHintsShown = false }
            return
        }
        guard !model.recordHintsShown else { return }
        let rest = DispatchWorkItem { [weak self] in
            guard let self, over() else { return }
            model.recordHintsShown = true
        }
        recordRest = rest
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: rest)
    }

    // MARK: The album of a song

    /// The song whose album is looked for, while it is read.
    private var albumLookup: URL?

    /// A song that plays alone in Muskey Player gets the album of its folder, which a swipe up on the record shows.
    /// The album that shows stays until a new album is found, so the record turns back with it.
    private func findAlbum() {
        guard model.queue.count == 1, let file = model.queue.first?.file, file.isFileURL else { return albumLookup = nil }
        guard file != model.album?.file, file != albumLookup else { return }
        albumLookup = file
        Task { @MainActor [weak self] in
            let album = await SongAlbum.find(for: file)
            guard let self, albumLookup == file else { return }
            albumLookup = nil
            guard !model.albumShown else { return }
            model.album = album
            if let album { log("album found: \(album.songs.count) songs beside the song that plays") }
        }
    }

    /// Plays the album from its song at `index`, and turns the record back. The song that plays only turns it back.
    private func playAlbum(from index: Int) {
        guard let album = model.album, album.songs.indices.contains(index) else { return }
        let current = model.queue.first { $0.id == model.queueCurrent }?.url
        if album.songs[index].url != current {
            log("playing the album from song \(index + 1) of \(album.songs.count)")
            // Each song goes to Recents on its own: a row for the folder would open every song under it.
            openedByPerson = true
            playingPreset = nil
            filePlayer.open(album.songs.map(\.url), start: index)
        }
        closeBack()
    }

    /// Keys while the album shows: ↑ and ↓ move the highlight, Return plays the album from it, and Q and Escape turn the
    /// record back. Space, N and P still play, pause and skip, and the other keys do nothing.
    /// ⌘I over the back of the record: the highlighted song of Recents, the highlighted song of the album, or the whole
    /// album when none is highlighted.
    private func editBackTags() {
        MainActor.assumeIsolated {
            if model.recentsFlipped {
                // Like Return, the first song when none is highlighted.
                guard let song = model.recents.first(where: { $0.id == model.recentsSelection }) ?? model.recents.first else { return }
                model.onRecentEditTags(song)
            } else if model.albumShown, let album = model.album {
                model.onAlbumEditTags(album.songs.firstIndex { $0.id == model.albumSelection })
            }
        }
    }

    private func handleAlbumKey(_ code: Int) -> Bool {
        guard let album = model.album else { return false }
        switch code {
        case kVK_ANSI_Q, kVK_Escape: closeBack()
        case kVK_UpArrow, kVK_DownArrow:
            let ids = album.songs.map(\.id)
            let at = model.albumSelection.flatMap { ids.firstIndex(of: $0) } ?? album.songs.firstIndex { $0.url == album.file } ?? 0
            model.albumSelection = ids[max(0, min(ids.count - 1, at + (code == kVK_DownArrow ? 1 : -1)))]
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if let index = album.songs.firstIndex(where: { $0.id == model.albumSelection }) { playAlbum(from: index) }
        case kVK_Space, kVK_ANSI_N, kVK_ANSI_P: return false
        default: break
        }
        return true
    }

    /// The scroll over the tempo or a stem that goes on: what it adjusts, the value when it began, and the fingers'
    /// travel since then, in points, up as positive.
    private var adjusting: (region: ScrollRegion, start: Double, travel: CGFloat)?
    /// A trackpad scroll that began over the tempo or a stem, until its first points say whether it goes up and down,
    /// which adjusts, or sideways, which is a swipe.
    private var adjustCandidate: (region: ScrollRegion, start: Double, travel: CGSize)?
    /// Ends a scroll of a mouse wheel, which has no phases, a moment after its last notch.
    private var adjustEnd: DispatchWorkItem?
    /// The last adjusting scroll ended: its momentum still belongs to it.
    private var adjustedAt = Date.distantPast

    /// A scroll that begins over the tempo of a song in Muskey Player changes its speed, by 1 % for every 6 points,
    /// and one that begins over a stem changes its volume, by 1 % for every 3 points. It adjusts the same thing
    /// until the fingers lift, even after the pointer has left it. Fingers moving up raise the value, with natural
    /// scrolling or without.
    private func adjust(_ event: NSEvent) -> Bool {
        let precise = event.hasPreciseScrollingDeltas
        // The momentum after the fingers lift isn't the hand's, so it adjusts nothing, and scrolls nothing else.
        if !event.momentumPhase.isEmpty { return adjusting != nil || Date().timeIntervalSince(adjustedAt) < 0.5 }
        if event.phase == .ended || event.phase == .cancelled {
            adjustCandidate = nil
            guard adjusting != nil else { return false }
            endAdjusting()
            return true
        }
        if event.phase == .began, precise {
            if let region = scrollRegion(at: event), let value = adjustedValue(region) {
                adjusting = nil
                adjustCandidate = (region, value, .zero)
                if Self.logKeys { log("scroll begins over \(region)", .debug) }
            } else if Self.logKeys, let view = panel.contentView {
                let local = view.convert(event.locationInWindow, from: nil)
                let places = model.scroll.frames.values.map { String(format: "%.0f,%.0f %.0fx%.0f", $0.frame.minX, $0.frame.minY, $0.frame.width, $0.frame.height) }
                log(String(format: "scroll begins over nothing to adjust at %.0f,%.0f (flipped %@, height %.0f): ", local.x, local.y, view.isFlipped ? "yes" : "no", view.bounds.height)
                    + places.joined(separator: " | "), .debug)
            }
        }
        if var candidate = adjustCandidate {
            // Over the time bar, a scroll sideways moves the song too, so it is never a swipe there.
            candidate.travel.width += candidate.region.seeks ? 0 : abs(event.scrollingDeltaX)
            candidate.travel.height += scrollTravel(event, for: candidate.region)
            guard candidate.travel.width + abs(candidate.travel.height) > 6 else {
                adjustCandidate = candidate
                return false
            }
            adjustCandidate = nil
            // Sideways: the swipe has seen every event so far and goes on.
            if Self.logKeys { log(abs(candidate.travel.height) > candidate.travel.width ? "the scroll adjusts" : "the scroll is a swipe", .debug) }
            guard abs(candidate.travel.height) > candidate.travel.width else { return false }
            adjusting = (candidate.region, candidate.start, candidate.travel.height)
            model.scroll.region = candidate.region
            Self.hideToolTip()
            return applyAdjusting()
        }
        // A trackpad scroll picks what it adjusts when it begins, above, and a wheel at each notch, keeping the last
        // one while the pointer is over nothing to adjust.
        if event.phase == .began {
            adjusting = nil
        } else if !precise, event.phase.isEmpty, let region = scrollRegion(at: event), let value = adjustedValue(region), adjusting?.region != region {
            adjusting = (region, value, 0)
            model.scroll.region = region
            Self.hideToolTip()
        }
        guard var current = adjusting else { return false }
        current.travel += scrollTravel(event, for: current.region) * (precise ? 1 : 8)
        adjusting = current
        let handled = applyAdjusting()
        if !precise {
            adjustEnd?.cancel()
            let end = DispatchWorkItem { [weak self] in self?.endAdjusting() }
            adjustEnd = end
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: end)
        }
        return handled
    }

    /// How far `event` moves the fingers, in points: up for the tempo and a stem, and up or right for the time bar,
    /// with natural scrolling or without.
    private func scrollTravel(_ event: NSEvent, for region: ScrollRegion) -> CGFloat {
        let sign: CGFloat = event.isDirectionInvertedFromDevice ? -1 : 1
        let up = sign * event.scrollingDeltaY
        return region.seeks ? up - sign * event.scrollingDeltaX : up
    }

    /// Sets the tempo, the volume or the place in the song from the travel so far, and the lift that goes with it.
    private func applyAdjusting() -> Bool {
        guard let current = adjusting else { return false }
        model.scroll.lift = tanh(current.travel / 60)
        switch current.region {
        case .tempo:
            let speed = min(max(((current.start + Double(current.travel) / 600) * 100).rounded() / 100, 0.5), fastestSpeed)
            if speed != currentSpeed { playSpeed(speed) }
        case let .stem(stem):
            let volume = min(max(((current.start + Double(current.travel) / 300) * 100).rounded() / 100, 0), 1.5)
            if volume != model.stemVolumes[stem] ?? 1 { setStemVolume(stem, volume) }
        case .timeBar, .waveform:
            // 400 points of travel cross the whole song, or the part that the close-up shows on a zoomed waveform, so
            // the song moves more finely the more it is zoomed. The bar shows the place, and the song moves there once
            // the fingers lift, so a player gets one seek per scroll.
            let across = current.region == .waveform ? closeUpShare : 1
            let fraction = min(max(current.start + Double(current.travel) / 400 * across, 0), 1)
            if model.scrub != fraction { model.scrub = fraction }
        case .instrument: return false
        }
        return true
    }

    /// AppKit keeps a tooltip on screen through a scroll that the monitor takes, even after the view drops its text,
    /// so the one over a stem is put away when the scroll starts to change the volume.
    static func hideToolTip() {
        guard let manager = NSClassFromString("NSToolTipManager") as? NSObject.Type,
              manager.responds(to: NSSelectorFromString("sharedToolTipManager")),
              let shared = manager.perform(NSSelectorFromString("sharedToolTipManager"))?.takeUnretainedValue() as? NSObject
        else { return }
        for name in ["abortToolTip", "orderOutToolTip"] where shared.responds(to: NSSelectorFromString(name)) {
            shared.perform(NSSelectorFromString(name))
            return
        }
    }

    private func endAdjusting() {
        adjustEnd?.cancel()
        adjustEnd = nil
        if case let .stem(stem) = adjusting?.region {
            log(String(format: "%@ at %.0f%%", stem.name.lowercased(), (model.stemVolumes[stem] ?? 1) * 100))
        }
        if adjusting?.region.seeks == true, let fraction = model.scrub {
            seek(toFraction: fraction)
            // The bar holds the place until the player reports the move.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                if self?.model.scrub == fraction { self?.model.scrub = nil }
            }
        }
        adjusting = nil
        adjustedAt = Date()
        model.scroll.region = nil
        model.scroll.lift = 0
    }

    /// The scroll that goes on began over the time bar or the waveform while the song couldn't move.
    private var scrollOverStillBar = false

    /// The pointer is over the time bar or the waveform, whether the song can move or not.
    private func overSeekPlace(_ event: NSEvent) -> Bool {
        guard let view = panel.contentView else { return false }
        let local = view.convert(event.locationInWindow, from: nil)
        let point = CGPoint(x: local.x, y: view.isFlipped ? local.y : view.bounds.height - local.y)
        return model.scroll.frames.values.contains { $0.region.seeks && $0.frame.contains(point) }
    }

    /// The tempo or the stem under the pointer, among the ones that can be adjusted now.
    private func scrollRegion(at event: NSEvent) -> ScrollRegion? {
        guard let view = panel.contentView else { return nil }
        let local = view.convert(event.locationInWindow, from: nil)
        let point = CGPoint(x: local.x, y: view.isFlipped ? local.y : view.bounds.height - local.y)
        return model.scroll.frames.values.first { $0.frame.contains(point) && adjustedValue($0.region) != nil }?.region
    }

    /// The value that a scroll over `region` starts from, or nil while it can't be adjusted.
    private func adjustedValue(_ region: ScrollRegion) -> Double? {
        switch region {
        case .tempo: model.speedAdjustable ? currentSpeed : nil
        case let .stem(stem): model.stemsAvailable ? model.stemVolumes[stem] ?? 1 : nil
        case .timeBar, .waveform: model.seekable ? playedFraction : nil
        // The preset's sheet takes the scrolls over it (`PresetSheetModel.scrolled`).
        case .instrument: nil
        }
    }

    /// How far the song has played, from 0 to 1, counting a seek that the player hasn't reported yet.
    private var playedFraction: Double? {
        guard let track = nowPlaying.track, let duration = track.duration, duration > 0 else { return nil }
        let pending = seekTarget.flatMap { $0.song == track.song && Date().timeIntervalSince($0.at) < 2 ? $0.seconds : nil }
        guard let position = pending ?? track.position(at: Date()) else { return nil }
        return min(max(position / duration, 0), 1)
    }

    /// The song that Muskey opened plays: the HUD opens on it as the hotkey opens it, unless it already shows. During a
    /// pitch change or with a key locked, that is the key picker, since the song change moves the song already.
    /// The song that Now Playing still names when Muskey Player starts another file. A listen doesn't take that song's
    /// key until Now Playing names the new one, for at most 3 seconds.
    private var staleSong: (song: [String?], until: Date)?

    private func filePlays() {
        if let song = nowPlaying.track?.song { staleSong = (song, Date().addingTimeInterval(3)) }
        fileStartedAt = Date()
        syncStemsCache()
        raisedForOpening = false
        let opened = openedByPerson
        openedByPerson = false
        // The HUD that showed the song while it opened, or that offered to open one, goes on to the listen. A closed
        // HUD shows only for a song that a person opened: the next song of the queue leaves it closed.
        guard (state == .idle && opened) || (state == .showing && model.phase == .idle && model.shown) else { return }
        (pitchActive && changesNeedPitch) || keptKey != nil ? pickKey() : start()
    }

    @objc private func stopPlaying() { filePlayer.close() }

    @objc private func saveFromMenu() { saveSong() }

    /// Stop Playing in the File menu works only while Muskey Player has a song, and Save Song only while the song
    /// can be saved with its changes.
    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(stopPlaying): filePlayer.hasSong
        case #selector(saveFromMenu): model.savable
        // Only with the library as the key window: the HUD and the tag sheet take ⌘↩ for their own buttons.
        case #selector(showPlayingInLibrary): playingFile != nil && libraryWindow?.isKeyWindow == true
        case #selector(showLibraryView(_:)):
            MainActor.assumeIsolated {
                // The view that shows has a checkmark while the library is open, and Hidden is there only while an
                // album is hidden.
                guard LibraryView.allCases.indices.contains(item.tag) else { return false }
                let view = LibraryView.allCases[item.tag]
                item.isHidden = !model.library.tabs.contains(view)
                item.state = libraryWindow?.isVisible == true && model.library.view == view ? .on : .off
                return !item.isHidden
            }
        default: true
        }
    }

    @objc private func openFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .movie]
        panel.allowsMultipleSelection = true
        // A folder of an album, an artist or a playlist opens as all of its songs.
        panel.canChooseDirectories = true
        showInFront(panel) { [weak self] chosen in
            if chosen { self?.open(panel.urls) }
        }
    }

    /// A link to a song or a video, or the path of a file, in a glass bar like the HUD's.
    @objc private func openLocation() {
        addingLocation = false
        dialogOpen = true
        locationPanel.show()
    }

    /// The open or save panel on screen, which a second Save Song or Open File brings to the front instead of opening
    /// another.
    private var shownPanel: NSSavePanel?

    /// Shows an open or save panel in front of the app that is active, with the keyboard on the panel. macOS brings
    /// only a regular app to the front, so Muskey shows in the Dock while the panel is open, as it does for Settings.
    /// The app that was in front gets the keyboard back afterwards, as when the HUD closes.
    ///
    /// The panel isn't modal: while `runModal` runs a save panel, the main queue runs almost nothing, so Muskey
    /// Player's moves never reached the stems from the cache. A region loop that went back to its start then
    /// lost the song, and the stems were separated as it played again.
    private func showInFront(_ panel: NSSavePanel, then done: @escaping (Bool) -> Void) {
        if let shownPanel { return shownPanel.makeKeyAndOrderFront(nil) }
        let accessory = NSApp.activationPolicy() == .accessory
        if accessory { NSApp.setActivationPolicy(.regular) }
        NSApp.takeFocus()
        // The HUD, karaoke's blur and the activity pill sit at the status bar's level, above the panel: the HUD hid
        // half of the save panel and took the clicks meant for its Format picker. They go below the panel while it is
        // open, and the panel goes above the floating level that they take meanwhile.
        let raised = NSApp.windows.filter { $0.isVisible && $0.level == .statusBar }
        raised.forEach { $0.level = .floating }
        panel.level = .modalPanel
        dialogOpen = true
        shownPanel = panel
        panel.begin { [weak self] response in
            guard let self else { return }
            shownPanel = nil
            dialogOpen = false
            raised.forEach { $0.level = .statusBar }
            if accessory, !NSApp.windows.contains(where: { $0.isVisible && $0.styleMask.contains(.titled) }) {
                MainActor.assumeIsolated { DockIcon.refresh() }
                if let lastOtherApp, lastOtherApp != .current { frontAfterClose(lastOtherApp) }
            }
            done(response == .OK)
        }
    }

    /// ⌘V over the HUD: plays the files or the link on the clipboard. Returns false when the clipboard holds neither.
    @discardableResult private func pasteSongs() -> Bool {
        let urls = Self.pastedURLs()
        guard !urls.isEmpty else { return false }
        open(urls)
        return true
    }

    /// Files or a link on the clipboard, for ⌘V over the HUD.
    private static func pastedURLs() -> [URL] {
        let board = NSPasteboard.general
        let files = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        if !files.isEmpty { return files }
        if let text = board.string(forType: .string), let url = FilePlayer.url(from: text) { return [url] }
        return []
    }

    private func registerHotKey(_ shortcut: Shortcut?) {
        hotKey = nil
        prefs.hotkeyFailed = false
        guard let shortcut else { return }
        do {
            hotKey = try HotKey(keyCode: shortcut.keyCode, modifiers: shortcut.modifiers) { [weak self] in
                // Someone is at the Mac: the sound that the remote muted plays again. While a phone listens, the song
                // plays on the phone, and the Mac sends its output silence whatever the mute says.
                if self?.phoneListening == false { self?.restoreRemoteMute() }
                self?.toggle(fromHotkey: true)
            }
        } catch {
            prefs.hotkeyFailed = true
            log("\(error); is \(shortcut.symbols) taken by another app?", .error)
        }
    }

    /// The hotkey only works while the app runs. An app that moved, like from ~/Applications to /Applications,
    /// registers again, so the login item opens this copy.
    private func updateLoginItem(_ enabled: Bool) {
        let path = Bundle.main.bundlePath
        // Only Muskey.app registers itself. macOS keys a login item by the code signature of the process that
        // registers it, so a copy of this binary elsewhere, like the one that overwrote the muskey tool in
        // Contents/Helpers before f923df7, would add a login item of its own, and the tool listened at every login.
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        // The login item is read and changed through a system daemon, which can be slow to answer, so it happens off
        // the main thread, one change at a time.
        Self.loginItemQueue.async { [weak self] in
            let service = SMAppService.mainApp
            guard enabled else {
                if service.status == .enabled { try? service.unregister() }
                return
            }
            guard service.status != .enabled || UserDefaults.standard.string(forKey: "loginItemPath") != path else { return }
            if service.status == .enabled { try? service.unregister() }
            do {
                try service.register()
                UserDefaults.standard.set(path, forKey: "loginItemPath")
            } catch {
                DispatchQueue.main.async { self?.log("adding the login item failed: \(error)", .error) }
            }
        }
    }

    private static let loginItemQueue = DispatchQueue(label: "muskey.login-item", qos: .utility)

    /// Settings and the key commands of its window and of the lyrics window, which work while one of them is the
    /// active window. The text editing commands are what make Command-V paste lyrics.
    private func mainMenu() -> NSMenu {
        let menu = NSMenu()
        let app = NSMenu()
        app.addItem(withTitle: "About Muskey", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        app.addItem(MainActor.assumeIsolated { FeedbackMenu.contactItem(.muskey, sendDebugData: { MuskeyFeedback.show() }) })
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Muskey", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
            .keyEquivalentModifierMask = [.command, .option]
        app.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit Muskey", action: #selector(NSApplication.terminate), keyEquivalent: "q")
        let file = NSMenu(title: "File")
        file.addItem(withTitle: "Open File…", action: #selector(openFile), keyEquivalent: "o").target = self
        file.addItem(withTitle: "Open URL…", action: #selector(openLocation), keyEquivalent: "u").target = self
        file.addItem(withTitle: "Library", action: #selector(showAlbums), keyEquivalent: "l").target = self
        file.addItem(withTitle: "Show in Library", action: #selector(showPlayingInLibrary), keyEquivalent: "\r").target = self
        file.addItem(withTitle: "Add Files to Queue…", action: #selector(addFiles), keyEquivalent: "O").target = self
        file.addItem(withTitle: "Add URL to Queue…", action: #selector(addLocation), keyEquivalent: "U").target = self
        file.addItem(withTitle: "Save Song…", action: #selector(saveFromMenu), keyEquivalent: "s").target = self
        file.addItem(withTitle: "Stop Playing", action: #selector(stopPlaying), keyEquivalent: "").target = self
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll), keyEquivalent: "a")
        // The views of the library, with the keys that the library takes.
        let view = NSMenu(title: "View")
        for (index, library) in LibraryView.allCases.enumerated() {
            let item = view.addItem(withTitle: library.title, action: #selector(showLibraryView(_:)), keyEquivalent: library.key)
            item.target = self
            item.tag = index
        }
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose), keyEquivalent: "w")
        // The library folds into the mini player instead of the Dock (LibraryWindow.performMiniaturize).
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize), keyEquivalent: "m")
        window.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom), keyEquivalent: "")
        window.addItem(.separator())
        window.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        for submenu in [app, file, edit, view, window] {
            menu.addItem(withTitle: submenu.title, action: nil, keyEquivalent: "").submenu = submenu
        }
        // AppKit lists the open windows under these items.
        NSApp.windowsMenu = window
        return menu
    }

    @objc private func showSettings() { settingsWindow.show() }

    /// What a restart for a silent update would interrupt, or nil. Music often plays while the screens sleep.
    @MainActor private var updateHold: String? {
        if model.playing { return "a song plays" }
        if model.mic != nil { return "the microphone records" }
        if WebStream.shared.listeners > 0 { return "a phone plays the sound of the Mac" }
        if LinkAdder.shared.busy || AlbumAdder.shared.busy { return "songs are being added" }
        if StemsSpeed.busy { return "a song is being separated" }
        return nil
    }

    /// A view of the View menu: the library opens on it, or shows it while it is open.
    @objc private func showLibraryView(_ item: NSMenuItem) {
        MainActor.assumeIsolated {
            guard LibraryView.allCases.indices.contains(item.tag) else { return }
            model.library.view = LibraryView.allCases[item.tag]
            if libraryWindow?.isVisible != true { showLibrary() }
        }
    }

    /// Quitting while the lyrics show keeps the words heard and the lines written so far, as closing the HUD does.
    func applicationWillTerminate(_: Notification) {
        accurate.detach()
        // A recording keeps its samples on disk and becomes a song file at the next launch.
        // A recording that is being written as a song file already is on disk, and the next launch finishes it.
        if model.mic?.finishing != true { micRecorder?.flush() }
        restoreRemoteMute()
        filePlayer.stop()
        cancelAutoListen()
        pitch.stop(waiting: true)
        lyricsSync.end()
        nowPlaying.watching = false
    }

    /// `killall` and Ctrl-C end the app without `applicationWillTerminate`, so they stop the pitch change here.
    /// A crash or SIGKILL can't be caught, but then Core Audio removes the tap and the aggregate device with the
    /// process, and a `.mutedWhenTapped` tap stops muting once nothing reads it.
    private func stopPitchOnSignals() {
        for number in [SIGTERM, SIGINT, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in
                self?.restoreRemoteMute()
                self?.pitch.stop(waiting: true)
                self?.lyricsSync.end()
                self?.filePlayer.stop()
                exit(0)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    /// Opening the app again while it runs, from Finder, the Dock or Spotlight, opens the library window, also over the
    /// HUD or the mini player. While a window of Muskey shows, it changes nothing: app switchers like rcmd send the same
    /// event when they only bring Muskey to the front, as when the notes window is focused.
    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        let windows = NSApp.windows.filter { $0.isVisible && $0.screen != nil && $0.styleMask.contains(.titled) }
        if !windows.isEmpty {
            log("reopen: \(windows.map { $0.title.isEmpty ? "untitled window" : $0.title }.joined(separator: ", ")) already shows, brought to the front")
            // An open from the Dock, Spotlight or Finder makes Muskey active without raising a window that sits behind
            // other apps' windows, so the windows come forward from the back one to the front one, keeping their order.
            let ordered = NSApp.orderedWindows.filter { windows.contains($0) }
            for window in ordered.reversed() { window.orderFront(nil) }
            ordered.first?.makeKey()
            return false
        }
        log("reopen: showing the library")
        showLibrary()
        return false
    }

    /// While a pitch change runs or a key is kept, the hotkey opens the key picker instead of starting another listen.
    /// The hotkey, and the command line, the first launch and `--listen`, which always listen: only the hotkey opens the
    /// sources, when Settings says so, and tells a double press apart.
    private func toggle(fromHotkey: Bool = false) {
        // While the microphone records, the hotkey brings its HUD back, also one that a phone hid.
        if micRecorder != nil {
            if panel.headless, micHeadless {
                micHeadless = false
                panel.headless = false
                log("the HUD that recorded hidden for the phone shows")
            }
            return showMic()
        }
        if state != .idle, panel.headless { return revealHeadless() }
        // A true double press opens the library window. The first press acts at once, so the HUD never waits to find
        // out whether a second one follows: it opens or closes, and the second press opens the library, with the HUD in
        // it. A slower second press toggles the HUD.
        let last = lastHotkeyPress
        if fromHotkey { lastHotkeyPress = Date() }
        if fromHotkey, let last, Date().timeIntervalSince(last) < Self.doublePress {
            lastHotkeyPress = nil
            log("hotkey pressed twice: the library")
            return showLibrary()
        }
        // The HUD in a library that another app covers comes out over that app, as the hotkey shows it over the app in
        // front, with what it showed in the library.
        if fromHotkey, let window = panel.dock, state != .idle, let covered = libraryCovered {
            panel.detach(home: true)
            window.fitHUD(nil, animated: false)
            log("hotkey: the HUD comes out of the library over the app in front (\(covered))")
            return
        }
        switch state {
        case .idle:
            guard fromHotkey else { return listenToSystem() }
            prefs.hotkeyAction == .sources ? showSources() : listenToSystem()
        // The sources wait for a choice, and the hotkey picks Live system sound.
        case .listening, .showing: model.sources ? listenFromSources() : dismiss()
        }
    }

    /// When the hotkey was pressed last, for telling a double press from two presses that toggle the HUD.
    private var lastHotkeyPress: Date?
    /// The time between the presses of a double press: the double-click speed of System Settings, within bounds that
    /// keep a quick close of the HUD from counting as one.
    private static var doublePress: TimeInterval { min(max(NSEvent.doubleClickInterval, 0.25), 0.5) }

    private func listenToSystem() {
        (pitchActive && changesNeedPitch) || keptKey != nil ? pickKey() : start()
    }

    /// Live system sound, or the hotkey, over the sources: the listen that the hotkey starts in the other mode.
    private func listenFromSources() {
        log("sources: listening to the system sound")
        model.sources = false
        listenToSystem()
    }

    /// The HUD with Live system sound in place of Nothing playing, the buttons that open a song, and the recents,
    /// without a listen: from the hotkey, or from a double press of it.
    private func showSources() {
        stopCapture()
        analyzer = nil
        follow = nil
        // A double press over the key picker leaves the pitch change as it was before the first press.
        if model.picking {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
            model.picking = false
        }
        session += 1
        state = .showing
        model.pending = nil
        model.key = nil
        model.phase = .idle
        model.sources = true
        model.shown = true
        panel.setInteraction(clickable: true, keyboard: true)
        panel.present()
        updateHoverKeys()
        log("sources shown without a listen")
        if AudioCapturePermission.status == .denied, !listenReminderDismissed { remindCapture(.listen) }
        showRecents()
    }

    private func start() {
        session += 1
        stayOpen = true
        state = .listening
        follow = nil
        followByPerson = false
        model.moved = nil
        model.pending = nil
        // The key of a song in Muskey Player is read from its file, which needs no permission: Muskey asks for it only
        // for a listen to a song that another app plays.
        if AudioCapturePermission.granted || listenFile != nil || fileStarting { return listen() }
        switch AudioCapturePermission.status {
        case .granted: listen()
        case .denied: listenRefused()
        case .undetermined:
            let current = session
            AudioCapturePermission.request { [self] granted in
                guard session == current, state == .listening else { return }
                granted ? listen() : listenRefused()
            }
        }
    }

    /// A listen to another app's song without System Audio Recording: the HUD shows the sources instead, with the ways
    /// to open a file or a link, and Live system sound as the reminder.
    private func listenRefused() {
        log("listening to other apps needs system audio recording, which is not allowed", .notice)
        listenReminderDismissed = false
        showSources()
        // The sources remind of a refusal by themselves, but not of the first one, which macOS may not have saved yet.
        if model.captureReminder != .listen { remindCapture(.listen) }
    }

    /// Muskey Player started a song that Now Playing doesn't name yet.
    private var fileStartedAt: Date?
    private var fileStarting: Bool {
        filePlayer.hasSong && !playsInFilePlayer && fileStartedAt.map { Date().timeIntervalSince($0) < Self.fileNameWait } == true
    }

    private static let fileNameWait = 4.0
    /// The listen that waits for Now Playing to name Muskey Player's song, to read its key from the file.
    private var fileWait: Int?

    /// Without System Audio Recording, a listen that started before Now Playing named Muskey Player's song reads the
    /// file once it does.
    private func readFileWhenNamed() {
        guard let wait = fileWait, wait == session, state == .listening else { return }
        guard let path = listenFile else { return }
        fileWait = nil
        readKey(of: path)
    }

    /// An open picker keeps its key and its keys during a listen that a song change started.
    private func listen() {
        cancelAutoListen()
        model.phase = .listening
        model.listenPaused = false
        model.progress = 0
        model.pitchFailed = false
        peak = 0
        estimated = false
        listenSong = nil
        remembered = nil
        lookedUp = nil
        let shownWithKey = model.shown && model.key != nil && !model.lyricsFocus && !model.libraryShown && model.glassFrame.width > 0
        model.shown = true
        if !model.picking {
            if shownWithKey { model.heldGlass = model.glassFrame.size }
            model.key = nil
            // The glass takes the mouse during the listen too, so it can be dragged away.
            panel.setInteraction(clickable: true, keyboard: false)
        }
        panel.present()
        startedAt = Date()
        listenHeardPlaying = false
        listenFromFile = false
        fileWait = nil
        if let path = listenFile { return readKey(of: path) }
        if !AudioCapturePermission.granted {
            guard fileStarting else { return listenRefused() }
            let current = session
            fileWait = current
            log("waiting for Now Playing to name Muskey Player's song, to read its key from the file")
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.fileNameWait) { [self] in
                guard fileWait == current, session == current, state == .listening else { return }
                fileWait = nil
                if let path = listenFile { return readKey(of: path) }
                fail(.failed, "Now Playing never named Muskey Player's song")
            }
            return
        }

        let tap = SystemAudioTap()
        self.tap = tap
        do {
            try tap.prepare()
            let analyzer = KeyAnalyzer(sampleRate: tap.sampleRate, speed: playedSpeed, recordTo: Self.stringOption("--wav"))
            self.analyzer = analyzer
            listenTapRate = tap.sampleRate
            try feed(tap, to: analyzer)
        } catch {
            return fail(.failed, "\(error)")
        }
        ticker = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() }
        startOnKnownKey()
    }

    /// The listen reads the song's file instead of recording the song as it plays.
    private var listenFromFile = false

    /// The file of the song that Muskey Player plays, which a listen reads instead of recording it.
    private var listenFile: String? {
        guard playsInFilePlayer, let path = filePlayer.current?.path, FileManager.default.isReadableFile(atPath: path) else { return nil }
        return path
    }

    /// A song that Muskey Player plays has its file, so its key comes from the whole file at once, whatever its length,
    /// instead of from a listen that records it as it plays. A key known from before still shows at once.
    private func readKey(of path: String) {
        listenFromFile = true
        listenSong = listenSong ?? nowPlaying.track?.song
        startOnKnownKey()
        guard state == .listening else { return }
        let current = session
        log("reading the key from the file")
        DispatchQueue.global(qos: .userInitiated).async {
            let read = KeyAnalyzer.read(path)
            DispatchQueue.main.async { [self] in
                guard session == current, state == .listening, listenFromFile else { return }
                guard let read else { return fail(.failed, "the song's file can't be read for its key") }
                state = .showing
                model.progress = 1
                log(String(format: "read %.1f s of the file in %.2f s", read.seconds, Date().timeIntervalSince(startedAt)))
                finishListen(read.result, peak: read.peak, bpm: read.tempo, elapsed: read.seconds)
            }
        }
    }

    /// Sends what the tap records to the listen's analyzer, whose estimates show while this listen runs.
    private func feed(_ tap: SystemAudioTap, to analyzer: KeyAnalyzer) throws {
        let current = session
        try tap.start { [weak self] samples in
            analyzer.append(samples) { result, peak in
                guard let self, self.session == current else { return }
                self.update(result, peak: peak)
            }
        }
    }

    /// The song paused during its listen, after it played: the recording and the ticker stop, and the analyzer keeps
    /// what it heard. The HUD keeps the song instead of offering to play, and the listen goes on when the song plays
    /// again. A listen that starts on a paused player still ends on Nothing playing.
    private func pauseListen() {
        guard state == .listening, listenPausedAt == nil else { return }
        // A song shorter than a listen stops at its end before the listen does: the key comes from all of it.
        if estimated, let track = nowPlaying.track, let duration = track.duration, let now = track.position(at: Date()), now >= duration - 1 {
            log("the song ended before the listen, which ends with it")
            return finish()
        }
        ticker?.invalidate()
        ticker = nil
        tap?.stop()
        tap = nil
        listenPausedAt = Date()
        listenPausedSong = nowPlaying.track?.song
        model.listenPaused = true
        log("the song paused, and the listen waits for it without recording")
        readPausedFile()
    }

    /// A song of the music folders that another app plays has its file on the Mac. When it pauses during its listen,
    /// the listen reads the key from the file instead of waiting for the song to play again.
    private func readPausedFile() {
        guard let track = nowPlaying.track, let title = track.title else { return }
        let current = session
        let song = listenPausedSong
        Task { @MainActor [self] in
            guard let path = await WebLibrary.shared.file(title: title, artist: track.artist, album: track.album, duration: track.duration) else {
                return log("the paused song isn't a file of the music folders, so its listen waits for it to play again")
            }
            guard session == current, state == .listening, listenPausedAt != nil, listenPausedSong == song else { return }
            stopCapture()
            analyzer = nil
            model.listenPaused = false
            log("the paused song is a file of the music folders, and its listen reads the file")
            readKey(of: path)
        }
    }

    /// The song of a paused listen plays again: a new recording goes to the same analyzer, and the listen's time goes
    /// on from where it stopped.
    private func resumeListen() {
        // Another song gets a listen of its own from the song change.
        guard let pausedAt = listenPausedAt, state == .listening, let analyzer, let track = nowPlaying.track, track.playing,
              track.song == listenPausedSong else { return }
        listenPausedAt = nil
        model.listenPaused = false
        startedAt += Date().timeIntervalSince(pausedAt)
        let tap = SystemAudioTap()
        do {
            try tap.prepare()
            // Another output device with another rate: the analyzer can't take its sound, so the listen starts over.
            guard tap.sampleRate == listenTapRate else {
                log("the song plays again at another sample rate, listening from the start")
                return listen()
            }
            try feed(tap, to: analyzer)
        } catch {
            return fail(.failed, "\(error)")
        }
        self.tap = tap
        ticker = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() }
        log("the song plays again, and so does the listen")
    }

    /// A song whose key a full listen found before shows that key at once, with no listen, unless Lock Key has to move
    /// it, which waits for the listen. A song with only Noiseblend's key starts on that key: the HUD shows it with its
    /// row right away, the listen still runs, and only its final estimate can change the key. Runs again on each Now
    /// Playing update until the first estimate, since the helper that reads the song starts with the HUD, and once
    /// more when Noiseblend answers. A click on the key listens again without either.
    private func startOnKnownKey() {
        guard state == .listening, !estimated, remembered == nil, let track = nowPlaying.track, track.playing else { return }
        if let stale = staleSong, stale.song == track.song, Date() < stale.until { return }
        // A paused player that Now Playing still names may not be what the Mac plays.
        listenSong = listenSong ?? track.song
        guard track.song == listenSong, !redetecting else { return }
        guard let known = knownKey(for: track.song) else {
            if lookedUp != track.song {
                lookedUp = track.song
                lookUpKey(track)
            }
            return
        }
        let key = known.key
        // A key remembered without its tempo, as before Muskey kept tempos, gets one more listen, which finds it.
        if !known.online, follow == nil, knownTempo(for: track.song) != nil { return finishOnKnownKey(key) }
        remembered = key
        log("starting on \(known.online ? "Noiseblend's" : "the remembered") \(key.name)")
        model.key = key
        noteKey(key, final: true, online: known.online)
        if let follow {
            shiftBase = key
            let current = session
            let wait = max(0, Self.originalKeyFor - Date().timeIntervalSince(songChangedAt))
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [self] in
                guard session == current, state == .listening, !followApplied, let key = model.key, follow == self.follow else { return }
                retarget(key, to: follow, final: false)
            }
        } else if model.picking {
            shiftBase = key
            if keptKey != nil { keptKey = model.heard }
            refreshStatus()
        }
        if !model.picking { panel.setInteraction(clickable: true, keyboard: false) }
        updateHoverKeys()
    }

    /// The key of a song that a listen found before, shown as a listen's result, with no listen.
    private func finishOnKnownKey(_ key: DetectedKey) {
        stopCapture()
        analyzer = nil
        state = .showing
        remembered = key
        model.key = key
        model.phase = .done
        noteKey(key, final: true)
        if model.picking || model.shift != 0 {
            shiftBase = key
            if model.picking, keptKey != nil { keptKey = model.heard }
            refreshStatus()
        }
        log("\(key.name), known from an earlier listen")
        showTempo()
        if !model.picking { panel.setInteraction(clickable: true, keyboard: false) }
        updateHoverKeys()
        if !model.picking, let delay = resultHideDelay { dismiss(after: delay) }
    }

    /// A click on the key: the song is listened to again as if no key were known for it, and the key that the listen
    /// finds replaces the remembered one.
    private func redetect() {
        guard model.saving == nil, model.phase == .done || model.phase == .listening else { return }
        log("re-detecting the key")
        stopCapture()
        analyzer = nil
        redetecting = true
        start()
    }

    private func update(_ result: EKResult, peak: Float) {
        guard state == .listening else { return }
        self.peak = peak
        estimated = true
        // A new song that the first estimate moved keeps that key and shift until the listen ends: on a real song,
        // the estimates can swing between two keys for a while, and each swing would change the pitch.
        if follow != nil, followApplied { return }
        if remembered != nil { return }
        // An open picker keeps its last key if an estimate comes back empty.
        model.key = DetectedKey(result) ?? (model.picking ? model.key : nil)
        guard let key = model.key else { return }
        noteKey(key, final: false)
        if let follow {
            shiftBase = key
            if Date().timeIntervalSince(songChangedAt) >= Self.originalKeyFor { retarget(key, to: follow, final: false) }
        } else if model.picking {
            // The rows relabel in place: each key's column is its shift, so the selected one doesn't move.
            shiftBase = key
            if keptKey != nil { keptKey = model.heard }
            refreshStatus()
        }
        // The first estimate brings the key strip, which needs clicks.
        if !model.picking { panel.setInteraction(clickable: true, keyboard: false) }
        updateHoverKeys()
    }

    private func tick() {
        if let track = nowPlaying.track, track.title?.isEmpty == false {
            if track.playing { listenHeardPlaying = true } else if listenHeardPlaying { return pauseListen() }
        }
        let elapsed = Date().timeIntervalSince(startedAt)
        model.progress = min(1, elapsed / seconds)
        // Nothing has made a sound in 3 seconds of a listen that the hotkey started, and no player says that it plays:
        // the HUD offers to play. A song that starts quietly gets its whole listen.
        if follow == nil, !model.picking, elapsed >= Self.idleAfter, peak < 0.0005, nowPlaying.track?.playing != true {
            return nothingPlays(after: elapsed)
        }
        // A song that starts quietly gets the whole listen when it has to be moved to the kept key.
        if ((follow == nil || followByPerson) && elapsed >= silenceAfter && estimated && peak < 0.0005) || elapsed >= seconds { finish() }
    }

    private func stopCapture() {
        ticker?.invalidate()
        ticker = nil
        tap?.stop()
        tap = nil
        listenPausedAt = nil
        model.listenPaused = false
    }

    private func finish() {
        guard state == .listening, let analyzer else { return }
        stopCapture()
        self.analyzer = nil
        state = .showing
        let current = session
        let elapsed = Date().timeIntervalSince(startedAt)

        analyzer.finish { [self] result, peak, bpm in
            guard session == current else { return }
            finishListen(result, peak: peak, bpm: bpm, elapsed: elapsed)
        }
    }

    /// The final key of a listen, or of a song's file, with the tempo found in the same audio.
    private func finishListen(_ result: EKResult, peak: Float, bpm: (bpm: Double, confidence: Float)?, elapsed: Double) {
        // A song of Muskey Player that starts with silence, like the intro of a live recording, has a file with the
        // rest of the song in it, so its key comes from the whole file instead of Nothing playing over a song that plays.
        if peak < 0.0005 || DetectedKey(result) == nil, !listenFromFile, !model.picking, let path = listenFile {
            log(String(format: "silence after %.1fs, the key is read from Muskey Player's file", elapsed))
            state = .listening
            return readKey(of: path)
        }
        let target = follow
        let byPerson = followByPerson
        follow = nil
        followByPerson = false
        guard peak >= 0.0005, let key = DetectedKey(result) else {
            if target != nil { return followFailed(String(format: "no key found in the new song after %.1fs", elapsed)) }
            let reason = String(format: "silence after %.1fs", elapsed)
            // The picker keeps the key that it opened on.
            if model.picking { return fail(.failed, reason) }
            // Nothing to show for a listen that heard no key, so the HUD offers what it can play instead: a file,
            // a link or the vinyl cabinet.
            redetecting = false
            log(reason, .notice)
            return nothingPlays(after: elapsed)
        }
        model.key = key
        model.phase = .done
        noteKey(key, final: true)
        // A listen during a pitch change hears the original song, so this is the key the change starts from.
        if let target {
            shiftBase = key
            retarget(key, to: target, final: true, byPerson: byPerson)
        } else if model.picking || model.shift != 0 {
            shiftBase = key
            if model.picking, keptKey != nil { keptKey = model.heard }
            refreshStatus()
        }
        log(String(format: "%@ (relative %@)  strength %.3f  %.1fs", key.name, key.relative.name, result.strength, elapsed), .notice)
        if let remembered, remembered != key { log("the full listen found \(key.name), not the \(remembered.name) that it started on") }
        let tempo = heardTempo(bpm, in: listenSong ?? nowPlaying.track?.song)
        if let song = listenSong, let track = nowPlaying.track, track.playing || listenFromFile, track.song == song {
            if prefs.rememberKeys { log(keyCache.store(key, strength: result.strength, bpm: tempo, for: song, replace: redetecting)) }
            if let id = KeyCache.id(song) { heardKeys[id] = (key, tempo) }
            keyLookup.heard(key, for: song)
            Task { @MainActor [weak self] in self?.model.library.keyHeard() }
        }
        redetecting = false
        updateHoverKeys()
        guard !model.picking else { return }
        panel.setInteraction(clickable: true, keyboard: false)
        if let delay = resultHideDelay { dismiss(after: delay) }
    }

    private func fail(_ phase: HUDModel.Phase, _ reason: String) {
        stopCapture()
        analyzer = nil
        redetecting = false
        state = .showing
        // The picker opened on an estimate, so it keeps that key rather than turning into an error.
        if model.picking {
            model.phase = .done
            return log(reason, .notice)
        }
        model.key = nil
        model.phase = phase
        model.shown = true
        panel.setInteraction(clickable: false, keyboard: false)
        panel.present()
        updateHoverKeys()
        log(reason, .notice)
        dismiss(after: 2)
    }

    private static let idleAfter = 3.0

    /// Nothing plays: the HUD stays up with an empty record that plays whatever macOS played last, and the buttons
    /// that open a file or a link. A song that starts meanwhile is listened to at once.
    private func nothingPlays(after elapsed: Double) {
        stopCapture()
        analyzer = nil
        state = .showing
        model.key = nil
        model.phase = .idle
        model.sources = false
        model.shown = true
        panel.setInteraction(clickable: true, keyboard: true)
        panel.present()
        updateHoverKeys()
        log(String(format: "nothing plays after %.1f s", elapsed))
        showRecents()
    }

    /// The recents as rows, kept from one time nothing plays to the next, so their covers are read once.
    private var recentRows: [String: QueueItem] = [:]

    /// Nothing plays: the empty record shows for a moment and turns over to the songs that Muskey Player played last.
    private func showRecents() {
        guard loadRecents() else { return }
        let current = session
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.recentsAfter) { [weak self] in
            guard let self, session == current, model.phase == .idle, model.shown, model.opening == nil, !model.queueShown, !model.albumShown else { return }
            model.turn.axis = .sideways
            // Return plays the song that played last, until ↑ and ↓ highlight another.
            model.recentsSelection = model.recents.first?.id
            model.recentsShown = true
            log("recents shown: \(model.recents.count) song\(model.recents.count == 1 ? "" : "s")")
            if Self.logKeys {
                log("recents: the HUD \(panel.isKeyWindow ? "has" : "doesn't have") the keyboard, \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "nothing") is in front", .debug)
            }
        }
    }

    /// The songs that Muskey Player played last, as rows, for the back of the record and for Recents in Albums.
    /// Returns false when there are none, and leaves the rows as they were.
    @discardableResult private func loadRecents() -> Bool {
        let entries = RecentSongs.load()
        guard !entries.isEmpty else { return false }
        model.recents = entries.map { entry in
            let id = entry.url.absoluteString
            if var row = recentRows[id] {
                // A listen since the last time may have found the song's key.
                if row.read, row.folder != row.url, prefs.rememberKeys {
                    let song: [String?] = [row.title, row.artist, row.album]
                    row.key = keyCache.key(for: song) ?? row.key
                    row.bpm = keyCache.bpm(for: song) ?? row.bpm
                    recentRows[id] = row
                }
                return row
            }
            var row = QueueItem(url: entry.url, cached: entry.song)
            if FilePlayer.isFolder(entry.url) {
                row.folder = entry.url
                row.title = entry.url.lastPathComponent
            }
            recentRows[id] = row
            return row
        }
        readRecentDetails()
        return true
    }

    /// Long enough for the empty record to be seen before it turns over.
    private static let recentsAfter = 0.7

    /// The title, artist and cover of each recent song that wasn't read yet, and the key that Muskey remembers for it.
    private func readRecentDetails() {
        for item in model.recents where !item.read && item.folder == item.url {
            readFolderDetails(item)
        }
        for item in model.recents where !item.read && item.folder != item.url {
            guard let file = item.file, FileManager.default.fileExists(atPath: file.path) else { continue }
            Task { @MainActor [weak self] in
                let details = await QueueItem.details(file, name: item.url.isFileURL ? nil : SongName.link(item.url))
                guard let self else { return }
                var row = recentRows[item.url.absoluteString] ?? item
                row.apply(details)
                let song: [String?] = [row.title, row.artist, row.album]
                if prefs.rememberKeys {
                    row.key = keyCache.key(for: song)
                    row.bpm = keyCache.bpm(for: song)
                }
                row.analysed = true
                recentRows[item.url.absoluteString] = row
                if let at = model.recents.firstIndex(where: { $0.id == row.id }) { model.recents[at] = row }
            }
        }
    }

    /// A folder in Recents shows the cover of its first song, or a cover image in the folder, and its song count with
    /// the first song's artist under its name.
    private func readFolderDetails(_ item: QueueItem) {
        let folder = item.url
        Task { @MainActor [weak self] in
            let songs = await Task.detached(priority: .utility) { FilePlayer.songs(in: folder) }.value
            let details = if let first = songs.first { await QueueItem.details(first) } else { QueueItem.Details?.none }
            // A playlist mixes artists: the artist shows only when the last song has the same one as the first.
            let lastArtist = if songs.count > 1, let last = songs.last { await QueueItem.details(last)?.artist } else { details?.artist }
            let cover = await Task.detached(priority: .utility) { () -> NSImage? in
                for name in ["cover", "folder", "front", "Cover", "Folder", "Front"] {
                    for ext in ["jpg", "jpeg", "png"] {
                        if let image = NSImage(contentsOf: folder.appending(path: "\(name).\(ext)")) { return image }
                    }
                }
                return nil
            }.value
            guard let self, var row = recentRows[folder.absoluteString] else { return }
            row.read = true
            row.analysed = true
            row.artwork = cover ?? details?.artwork
            let count = songs.count >= FilePlayer.folderLimit ? "\(FilePlayer.folderLimit)+ songs" : "\(songs.count) song\(songs.count == 1 ? "" : "s")"
            let artist = details?.artist.flatMap { $0 == lastArtist ? $0 : nil }
            row.detail = [artist, count].compactMap { $0 }.joined(separator: " · ")
            recentRows[folder.absoluteString] = row
            if let at = model.recents.firstIndex(where: { $0.id == row.id }) { model.recents[at] = row }
        }
    }

    private func removeRecent(_ song: QueueItem) {
        log("recents: removed song \((model.recents.firstIndex { $0.id == song.id } ?? 0) + 1) of \(model.recents.count)")
        RecentSongs.remove(song.url)
        recentRows[song.url.absoluteString] = nil
        let at = model.recents.firstIndex { $0.id == song.id }
        model.recents.removeAll { $0.id == song.id }
        if model.recentsSelection == song.id {
            model.recentsSelection = at.flatMap { model.recents.isEmpty ? nil : model.recents[min($0, model.recents.count - 1)].id }
        }
        if model.recents.isEmpty { model.recentsShown = false }
    }

    private func clearRecents() {
        log("recents: cleared \(model.recents.count) songs")
        RecentSongs.clear()
        recentRows = [:]
        model.recentsShown = false
        model.recentsSelection = nil
        model.recents = []
    }

    private var recentsKeyMonitor: Any?

    /// ↑ and ↓ highlight the song before or after, and Return plays the highlighted song. Returns false for the other
    /// keys, which go on to the usual handling.
    private func handleRecentsKey(_ code: Int) -> Bool {
        let songs = model.recents
        guard !songs.isEmpty else { return false }
        switch code {
        case kVK_UpArrow, kVK_DownArrow:
            let at = model.recentsSelection.flatMap { id in songs.firstIndex { $0.id == id } }
            let next = at.map { max(0, min(songs.count - 1, $0 + (code == kVK_DownArrow ? 1 : -1))) } ?? 0
            model.recentsSelection = songs[next].id
        case kVK_Return, kVK_ANSI_KeypadEnter:
            let song = songs.first { $0.id == model.recentsSelection } ?? songs[0]
            log("recents: Return plays song \(songs.firstIndex { $0.id == song.id }.map { $0 + 1 } ?? 1) of \(songs.count)")
            model.onRecentPlay(song)
        // Delete removes the highlighted song, and the one after it is highlighted.
        case kVK_Delete, kVK_ForwardDelete:
            guard let song = songs.first(where: { $0.id == model.recentsSelection }) else { return true }
            log("recents: Delete removes song \(songs.firstIndex { $0.id == song.id }.map { $0 + 1 } ?? 1) of \(songs.count)")
            removeRecent(song)
        default:
            return false
        }
        return true
    }

    /// A song plays while the HUD offers to play one: the listen starts over on it.
    private func listenWhenPlaying() {
        // The song of another app still plays while a link downloads, and the listen waits for the song that opens.
        guard model.phase == .idle, model.shown, model.opening == nil, nowPlaying.track?.playing == true else { return }
        // Without System Audio Recording, only a song in Muskey Player gets a listen, which reads its file.
        guard AudioCapturePermission.granted || listenFile != nil || fileStarting else { return }
        log("a song plays, listening")
        start()
    }

    private func dismiss(after delay: TimeInterval) {
        let current = session
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [self] in
            // A song that opens keeps the HUD until it plays, and a recording from the microphone keeps it until it stops.
            guard session == current, !model.picking, model.opening == nil, model.mic == nil else { return }
            // In the library, the HUD stays until it is closed, as the library does.
            if panel.docked { return }
            // The pointer is on the result, likely on its way to Change Key.
            // Albums keeps the HUD up while it shows, like the pointer.
            if model.hovering || model.libraryShown { return dismiss(after: 1.5) }
            dismiss()
        }
    }

    /// Turns the HUD into the key picker: from a listen's first estimate (the listen keeps going), from a result,
    /// or from the hotkey and the menu bar item while a pitch change runs.
    private func pickKey() {
        guard !model.picking else { return }
        let fromHUD = (state == .listening || (state == .showing && model.phase == .done)) ? model.key : nil
        if fromHUD == nil {
            guard let base = shiftBase else { return }
            stopCapture()
            analyzer = nil
            session += 1
            state = .showing
            model.key = base
            model.phase = .done
        }
        shiftBase = model.key
        model.picking = true
        model.shown = true
        warmUpStems()
        panel.present()
        panel.setInteraction(clickable: true, keyboard: true)

        keyMonitor = keyMonitor ?? NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            // A key that can be held already acted when it went down. Its first repeat starts the hold, its other
            // repeats do nothing, and its release ends the watch for the hold.
            if event.type == .keyUp {
                self?.releaseKey(Int(event.keyCode))
                return event
            }
            let flags = event.modifierFlags
            // ⌘⌥C moves the HUD back home, in every state, also while a song is saved, the shortcuts show or the vinyl
            // cabinet does.
            if let self, event.window === self.panel, flags.intersection(.deviceIndependentFlagsMask) == [.command, .option],
               Int(event.keyCode) == kVK_ANSI_C {
                self.panel.returnHome()
                return nil
            }
            // Albums over the key picker takes the HUD's keys through its own monitor.
            if let self, self.model.libraryShown, self.model.mic == nil, self.model.saving == nil, event.window === self.panel { return event }
            if event.isARepeat, let self, self.heldKey?.code == Int(event.keyCode) {
                self.holdKey()
                return nil
            }
            // While a song is saved, the HUD takes none of its keys but Escape, which closes it. ⌘Q and the other
            // menu keys still work.
            if let self, self.model.saving != nil, event.window === self.panel {
                if Int(event.keyCode) == kVK_Escape { return self.handleKey(kVK_Escape, shift: false, option: false) ? nil : event }
                return flags.contains(.command) && !Self.hudCommandKeys.contains(Int(event.keyCode)) ? event : nil
            }
            // The shortcuts hide what the HUD's keys with Command change, so those keys wait until they close.
            if let self, self.model.shortcuts, event.window === self.panel, flags.contains(.command) {
                return Self.hudCommandKeys.contains(Int(event.keyCode)) ? nil : event
            }
            // ⌘V plays the file or the link on the clipboard, while the HUD takes the keyboard, and ⇧⌘V adds it to the queue.
            if let self, event.window === self.panel, flags.contains(.command), Int(event.keyCode) == kVK_ANSI_V {
                return (flags.contains(.shift) ? self.addCopied() : self.pasteSongs()) ? nil : event
            }
            // ⌘A selects every song of the queue.
            if let self, self.model.queueShown, event.window === self.panel, flags.contains(.command), Int(event.keyCode) == kVK_ANSI_A {
                self.model.queueSelection = Set(self.model.queue.map(\.id))
                return nil
            }
            // ⌘⌫ takes the song back to how it was: its key, its tempo and every stem.
            if let self, self.model.picking || self.model.phase == .idle, event.window === self.panel, flags.contains(.command),
               Int(event.keyCode) == kVK_Delete {
                self.resetAll()
                return nil
            }
            // ⌘O and ⌘U open a file or a link, and with Shift they add it to the queue.
            if let self, event.window === self.panel, flags.contains(.command),
               [kVK_ANSI_O, kVK_ANSI_U].contains(Int(event.keyCode)) {
                switch (Int(event.keyCode) == kVK_ANSI_O, flags.contains(.shift)) {
                case (true, false): self.openFile()
                case (false, false): self.openLocation()
                case (true, true): self.addFiles()
                case (false, true): self.addLocation()
                }
                return nil
            }
            // ⌘L opens Albums, the Library.
            if let self, event.window === self.panel, flags.intersection([.command, .option, .control, .shift]) == .command,
               Int(event.keyCode) == kVK_ANSI_L {
                self.showAlbums()
                return nil
            }
            // ⌘+ and ⌘− zoom the waveform, and ⌘0 shows the whole song again.
            if let self, event.window === self.panel, flags.contains(.command), !flags.contains(.option),
               [kVK_ANSI_Equal, kVK_ANSI_Minus, kVK_ANSI_KeypadPlus, kVK_ANSI_KeypadMinus, kVK_ANSI_0, kVK_ANSI_Keypad0].contains(Int(event.keyCode)) {
                let code = Int(event.keyCode)
                self.zoomWaveform([kVK_ANSI_0, kVK_ANSI_Keypad0].contains(code) ? 0 : [kVK_ANSI_Equal, kVK_ANSI_KeypadPlus].contains(code) ? 1.5 : 1 / 1.5)
                return nil
            }
            // ⌘K opens karaoke, or closes it.
            if let self, self.model.picking, event.window === self.panel, flags.contains(.command), !flags.contains(.option),
               Int(event.keyCode) == kVK_ANSI_K {
                self.toggleKaraoke()
                return nil
            }
            // ⌘S saves the song with its changes.
            if let self, self.model.picking, event.window === self.panel, flags.contains(.command), !flags.contains(.option),
               Int(event.keyCode) == kVK_ANSI_S, self.model.savable {
                self.saveSong()
                return nil
            }
            // Typing in the lyrics editor, or a time of the region loop, stays in the field.
            if self?.loopTyping == true { return event }
            guard let self, self.model.picking, !flags.contains(.command), !flags.contains(.control),
                  event.window == nil || event.window === self.panel else { return event }
            return self.pressKey(Int(event.keyCode), shift: flags.contains(.shift), option: flags.contains(.option)) ? nil : event
        }
        updateHoverKeys()
    }

    /// A number key of an instrument, a letter of a key, W or R, which do one thing when pressed and another when held.
    /// The press acts as the key goes down, so that a tap never waits, and the hold takes its place, the way the accent
    /// menu of macOS replaces a letter that was already typed.
    private struct HeldKey {
        let code: Int
        let hold: () -> Void
        let timer: Timer
        var held = false
    }

    private var heldKey: HeldKey?
    /// The key being handled was just pressed, by a person, so the keys that can be held watch for the hold.
    private var holdable = false

    /// A key that a person pressed, as the HUD's key events and the keys over the HUD get it.
    @discardableResult private func pressKey(_ code: Int, shift: Bool, option: Bool) -> Bool {
        // Another key that came first ends the hold of the one before, as does a release that was lost.
        if let waiting = heldKey { releaseKey(waiting.code) }
        holdable = true
        defer { holdable = false }
        return handleKey(code, shift: shift, option: option)
    }

    /// "Delay until repeat" in Keyboard settings, kept between 0.2 and 0.8 seconds.
    private static var holdDelay: Double { min(0.8, max(0.2, NSEvent.keyRepeatDelay)) }

    /// Runs `press` at once, and `hold` after the hold delay while the key is still down. `hold` starts from the state
    /// that `press` left, so it puts back what it needs of the state before the press.
    private func pressOrHold(_ code: Int, press: () -> Void, hold: @escaping () -> Void) {
        press()
        let timer = Timer.scheduledTimer(withTimeInterval: Self.holdDelay, repeats: false) { [weak self] _ in
            self?.holdKey()
        }
        heldKey = HeldKey(code: code, hold: hold, timer: timer)
    }

    private func holdKey() {
        guard var key = heldKey, !key.held else { return }
        key.timer.invalidate()
        key.held = true
        heldKey = key
        if Self.logKeys { log("key \(key.code) held", .debug) }
        key.hold()
    }

    private func releaseKey(_ code: Int) {
        guard let key = heldKey, key.code == code else { return }
        key.timer.invalidate()
        heldKey = nil
    }

    /// The keys with Command that the HUD uses, which a save in progress turns off.
    private static let hudCommandKeys: Set<Int> = [kVK_ANSI_V, kVK_Delete, kVK_ANSI_O, kVK_ANSI_U, kVK_ANSI_K, kVK_ANSI_S, kVK_ANSI_L]

    /// Letter keys: A picks the A in the song's mode, Option the A in the other mode, and Shift the key with a sharp or
    /// flat on A.
    private static let letters: [Int: Character] = [
        kVK_ANSI_C: "C", kVK_ANSI_D: "D", kVK_ANSI_E: "E", kVK_ANSI_F: "F", kVK_ANSI_G: "G", kVK_ANSI_A: "A", kVK_ANSI_B: "B",
    ]

    /// Keys of the key picker, from the picker's own key events or from the hotkeys that hovering over the HUD
    /// registers. Returns false for a key it doesn't use.
    @discardableResult private func handleKey(_ code: Int, shift: Bool, option: Bool) -> Bool {
        if Self.logKeys { log("key \(code)\(shift ? " shift" : "")\(option ? " option" : "")", .debug) }
        // While the microphone records, the HUD shows the recording alone, and the keys of what it covers would act
        // out of sight: Space would play a song into the recording. Space pauses or resumes it, Return and Escape
        // stop it and keep it, as Escape closes everything else, and the other keys do nothing. Cancel Recording in
        // the menu deletes it.
        if model.mic != nil {
            switch code {
            case kVK_Space: pauseMic(model.mic?.paused != true)
            case kVK_Return, kVK_ANSI_KeypadEnter, kVK_Escape: stopMic()
            default: break
            }
            return true
        }
        // A save in progress leaves the HUD only Escape, which closes it while the save goes on.
        if model.saving != nil {
            if code == kVK_Escape { dismiss() }
            return true
        }
        // Albums covers the rest of the HUD, so it takes only its own keys.
        if model.libraryShown {
            _ = handleAlbumsKey(code, flags: shift ? .shift : option ? .option : [])
            return true
        }
        // A song that opens leaves it Escape, which cancels it as Cancel does, and Backspace, which closes the HUD
        // while the song keeps opening, as Continue in Background does. On a failure, Escape dismisses it.
        if model.opening != nil {
            if code == kVK_Escape { cancelOpening() }
            if code == kVK_Delete { continueOpeningInBackground() }
            return true
        }
        // ? shows every key and gesture in place of the HUD, and closes them again, on whichever key types ? in the
        // keyboard layout. While they show, Escape closes them too, and the other keys do nothing, since what they
        // change is hidden under them.
        if let question = LayoutKey.questionMark, code == question.code, shift == question.shift, option == question.option {
            model.shortcuts.toggle()
            return true
        }
        if model.shortcuts {
            if code == kVK_Escape { model.shortcuts = false }
            return true
        }
        // The tags of a download on the back of the record: Tab starts typing in its Title, Return keeps the song with
        // its tags, and Escape turns the record back without changing them.
        if model.tagsDraft != nil, !shift, !option, [kVK_Tab, kVK_Escape, kVK_Return, kVK_ANSI_KeypadEnter].contains(code) {
            switch code {
            case kVK_Tab: model.tagsFocusRequest += 1
            case kVK_Escape: closeTags()
            default: model.tagsKeepRequest += 1
            }
            return true
        }
        // After K, the lock is open, and K, T or I toggles Lock Key, Lock Tempo or Lock Instruments, ahead of what
        // those keys do alone: T opens the notes picker only when K came before it. Escape folds the lock, and any
        // other key folds it and does what it does alone.
        if model.lockChord {
            if !shift, !option, let toggle = [kVK_ANSI_K: toggleKeep, kVK_ANSI_T: toggleKeepTempo, kVK_ANSI_I: toggleKeepInstruments][code] {
                toggle()
                openLockChord()
                return true
            }
            closeLockChord()
            if code == kVK_Escape { return true }
        }
        // The stem picker of T takes the numbers, Return and Escape, and leaves Space to play or pause.
        if model.notesPicking != nil {
            switch code {
            case kVK_Escape, kVK_ANSI_T: closeNotesPicker()
            case kVK_Return, kVK_ANSI_KeypadEnter: startNotes(full: option)
            case kVK_Tab: pickNotesPart(whole: model.notesPicking?.wholeSong == false)
            case kVK_Space: playPause()
            default:
                if let digit = Self.digitKeys.firstIndex(of: code), digit > 0, let stems = model.notesPicking?.stems, digit <= stems.count {
                    selectNotesStem(stems[digit - 1])
                }
            }
            return true
        }
        if model.queueShown, !model.lyricsFocus, handleQueueKey(code, shift: shift) { return true }
        if model.albumShown, !model.lyricsFocus, !shift, !option, handleAlbumKey(code) { return true }
        if model.recentsFlipped, !shift, !option, handleRecentsKey(code) { return true }
        // Over the tab of an end of the region loop, ← and → nudge that end, and by a beat with ⌥.
        if let end = model.wave.loopEnd, model.loop != nil, !shift, code == kVK_LeftArrow || code == kVK_RightArrow {
            nudgeLoopEnd(end, by: code == kVK_RightArrow ? 1 : -1, beat: option)
            return true
        }
        // Over the waveform and its lanes, ← and → move the song 5 seconds in every layout. A song that can't move
        // leaves them doing nothing, so that they never change the key or the chords out of sight.
        if model.wave.hovered, !shift, !option, code == kVK_LeftArrow || code == kVK_RightArrow {
            if model.seekable { seek(by: code == kVK_RightArrow ? 5 : -5) } else { log("seek: the player ignores seeks or the lyrics delay runs") }
            return true
        }
        // And 0 goes to the start of the region loop, or of the song, and 1 to 9 to the bars that it numbers. With no
        // numbered bars, 1 to 9 keep their usual meaning, which mutes the stems.
        if model.wave.hovered, !shift, !option, let digit = Self.digitKeys.firstIndex(of: code), digit == 0 || waveformNumbersBars {
            waveformDigit(digit)
            return true
        }
        // With chords over the lyrics, ← and → move the song a semitone, and ⌥← and ⌥→ move the capo, which changes
        // only the chords shown.
        // Over the record, they still seek.
        if model.lyricsShown, !model.karaokeKeys, !model.overRecord, !model.chords.isEmpty, !shift, code == kVK_LeftArrow || code == kVK_RightArrow {
            let step = code == kVK_RightArrow ? 1 : -1
            if option { setCapo(model.capo + step) } else { change(to: model.shift + step) }
            return true
        }
        if model.verdictShown, let verdict = model.blendVerdict, !shift, !option, code == kVK_ANSI_Y || code == kVK_ANSI_X {
            verdict.judge(code == kVK_ANSI_Y ? .liked : .excluded)
            return true
        }
        // Q turns the record over to the queue, in both layouts.
        // J searches the library.
        if code == kVK_ANSI_J, !shift, !option, !model.lyricsFocus {
            toggleJump()
            return true
        }
        if code == kVK_ANSI_Q, !shift, !option, !model.lyricsFocus, !model.otherPlayer {
            toggleQueue()
            return true
        }
        // T shows the stems to transcribe into notes.
        if code == kVK_ANSI_T, !shift, !option, !model.lyricsFocus {
            toggleNotesPicker()
            return true
        }
        if !shift, handleSongKey(code, option: option) { return true }
        // With the key row hidden, the keys that change the pitch would change it out of sight.
        if handleStemKey(code, option: option) { return true }
        if model.speedAdjustable, let step = Self.speedKeys[code] {
            changeSpeed(by: step)
            return true
        }
        if code == kVK_Space {
            playPause()
            return true
        }
        // W shows or hides the waveform in every layout, and holding it, or ⌥W, splits it into the lanes of the stems.
        if code == kVK_ANSI_W, !shift {
            if option {
                toggleWaveformLanes()
            } else if holdable {
                let shown = prefs.waveform
                pressOrHold(code, press: toggleWaveform, hold: { [weak self] in self?.holdWaveform(shown: shown) })
            } else {
                toggleWaveform()
            }
            return true
        }
        // R starts the region loop, ends it and clears it, in every layout. ⇧R doesn't snap the end, and holding R, or
        // ⌥R, loops the whole song, since a held key does what the key does with ⌥ everywhere in the HUD.
        if code == kVK_ANSI_R {
            if option {
                toggleSongLoop()
            } else if holdable, !shift {
                // The press clears a loop that is set, so a hold that finds the whole song looped leaves it cleared.
                let songLooped = model.loop.map { loop in nowPlaying.track?.duration.map { loop.coversSong($0) } ?? false } ?? false
                pressOrHold(code, press: { pressLoop(snapping: true) }, hold: { [weak self] in
                    if !songLooped { self?.toggleSongLoop() }
                })
            } else {
                pressLoop(snapping: !shift)
            }
            return true
        }
        if model.lyricsShown {
            switch code {
            // Escape closes the lyrics, karaoke with them, as it closes the queue or an album, and a second Escape
            // closes the HUD.
            case kVK_Escape: toggleLyrics()
            case kVK_Return, kVK_ANSI_KeypadEnter: toggleLyricsFocus()
            case kVK_ANSI_L: toggleLyrics()
            // Karaoke has no layout button, and the layout under it would change out of sight.
            case kVK_ANSI_S where !model.lyricsFocus: toggleLayout()
            case kVK_ANSI_K: openLockChord()
            // Karaoke changes the key with the keys of the key row, which shows while the pointer is over the key
            // at the top. Delete in the original key has nothing to undo, and leaves karaoke as it is.
            case kVK_Delete where model.lyricsFocus && model.shift == 0 && !model.relative && model.pending == nil: break
            default:
                guard model.lyricsFocus else { return false }
                return handlePitchKey(code, shift: shift, option: option)
            }
            return true
        }
        switch code {
        case kVK_ANSI_L: toggleLyrics()
        // Return plays or opens something everywhere else in the HUD, so in the key row it does nothing, and only
        // Escape closes.
        case kVK_Escape: closeHUD()
        // In the original key, with no move waiting for a new song's key, there is nothing to undo, and Delete does
        // nothing.
        case kVK_Delete where model.shift == 0 && !model.relative && model.pending == nil: break
        case kVK_Delete: change(to: 0, relative: false)
        case kVK_ANSI_K: openLockChord()
        case kVK_ANSI_S: toggleLayout()
        default: return handlePitchKey(code, shift: shift, option: option)
        }
        return true
    }

    /// Keys 0 to 9, for the seeks over the record and in karaoke.
    private static let digitKeys = [kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]

    /// N and P play the next and the previous song in every layout. With the lyrics, ← and → seek 5 seconds back or
    /// ahead, except while karaoke shows its key row, which takes them for the key. In karaoke, 0 starts the song over
    /// and 1 to 9 move it to a tenth of its length, except while the stems show, which take the numbers. The seeks
    /// exist while the player takes them and the lyrics delay doesn't run (`model.seekable`). With the stems separated
    /// live, a seek starts them over at the new place.
    private func handleSongKey(_ code: Int, option: Bool) -> Bool {
        // Over the record and its time bar, ← → move the song 5 seconds, 0 starts it over and 1 to 9 move it to a
        // tenth of its length, in every layout. The numbers mute no stem there, even while a seek can't be instant.
        if model.overRecord, !option {
            switch code {
            case kVK_LeftArrow where model.seekable: seek(by: -5); return true
            case kVK_RightArrow where model.seekable: seek(by: 5); return true
            case kVK_ANSI_0 where model.restartable: startOver(); return true
            default:
                if let digit = Self.digitKeys.firstIndex(of: code), digit > 0 {
                    if model.seekable { seek(toFraction: Double(digit) / 10) } else { log("seek: the player ignores seeks or the lyrics delay runs") }
                    return true
                }
            }
        }
        switch code {
        case kVK_ANSI_N where !option: skip(1)
        case kVK_ANSI_P where !option: skip(-1)
        case kVK_LeftArrow where model.seekable && model.lyricsShown && !model.karaokeKeys: seek(by: -5)
        case kVK_RightArrow where model.seekable && model.lyricsShown && !model.karaokeKeys: seek(by: 5)
        // In karaoke, 0 starts the song over in every player, as karaoke's own start does, unless the stems show.
        case kVK_ANSI_0 where model.restartable && model.lyricsFocus && !option && !(model.stemsAvailable && model.karaokeStems): startOver()
        // Karaoke's arrows change the key only while its key row shows, so they never change it out of sight.
        case kVK_LeftArrow where model.lyricsFocus && !model.karaokeKeys, kVK_RightArrow where model.lyricsFocus && !model.karaokeKeys: break
        default:
            guard model.seekable, model.lyricsFocus, !option, !(model.stemsAvailable && model.karaokeStems), let digit = Self.digitKeys.firstIndex(of: code)
            else { return false }
            seek(toFraction: Double(digit) / 10)
        }
        return true
    }

    /// The keys 0 to 9 over the waveform. 0 goes to the start of the region loop, or to the song's start without one,
    /// and 1 to 9 to the bars that the waveform numbers.
    private func waveformDigit(_ digit: Int) {
        guard model.seekable else { return log("seek: the player ignores seeks or the lyrics delay runs") }
        if digit == 0 {
            if let loop = model.loop { return seek(to: loop.start, flash: "repeat") }
            return model.restartable ? startOver() : seek(to: 0, flash: "0%")
        }
        let bars = waveformBars()
        guard digit <= min(9, bars.count) else { return log("seek: the waveform numbers \(bars.count) bars") }
        log("seek: bar \(digit) of the waveform")
        seek(to: bars[digit - 1], flash: "\(digit).circle")
    }

    /// The waveform numbers bars, which 1 to 9 go to: a region loop is set or the waveform shows a close-up, and the
    /// song's tempo is known.
    private var waveformNumbersBars: Bool {
        model.shownTempo != nil && (model.loop?.end != nil || model.wave.zoom > 1.05 && (model.card || model.waveformStyle == .ribbon))
    }

    /// The share of the song that the close-up of the waveform shows, as `WaveformView` spans it, or 1 for the whole
    /// song.
    private var closeUpShare: Double {
        guard model.wave.zoom > 1.05, model.card || model.waveformStyle == .ribbon,
              let duration = nowPlaying.track?.duration, duration > 0 else { return 1 }
        return min(1, max(4, duration / model.wave.zoom) / duration)
    }

    /// The bars that the waveform numbers, as `WaveformView` finds them for the close-up around the playhead.
    private func waveformBars() -> [Double] {
        guard let track = nowPlaying.track, let duration = track.duration, duration > 0 else { return [] }
        let zoomed = model.wave.zoom > 1.05 && (model.card || model.waveformStyle == .ribbon)
        let span = max(4, duration / model.wave.zoom)
        let now = track.position(at: Date()) ?? 0
        return WaveformBars.starts(loop: model.loop, bpm: model.shownTempo?.bpm, closeUp: zoomed ? now - span / 2 ... now + span / 2 : nil)
    }

    /// The position that the last seek asked for, until the player reports it, so that quick presses add up.
    private var seekTarget: (song: [String?], seconds: Double, at: Date)?
    /// Checks that the player moved the song, a few seconds after a seek.
    private var seekCheck: DispatchWorkItem?
    /// The path that moved the song in each player, which its next seeks take at once.
    private var seekPaths: [String: SeekPath] = [:]
    /// `--seek-path elapsed|command|script` sends every seek through that path alone, for testing each one.
    private static let forcedSeekPath = TestFlags.value("--seek-path").flatMap(SeekPath.init(rawValue:))
    /// `--seek-ignore elapsed,command` sends nothing through those paths, as a player that ignores them would have it,
    /// for testing the fallbacks.
    private static let ignoredSeekPaths = Set((TestFlags.value("--seek-ignore") ?? "").split(separator: ",").compactMap { SeekPath(rawValue: String($0)) })
    /// Players that left the song where it was after a seek. The seek keys leave them alone until Muskey quits.
    private var unseekable: Set<String> = []

    /// The key 0 in karaoke: the song starts over, at once while the stems are off, and with karaoke's own start
    /// while they play: the sound dips, the song plays from its start under the countdown, and it rewinds to the start
    /// without the muted stems.
    private func startOver() {
        guard let track = nowPlaying.track, track.title?.isEmpty == false else { return }
        if let id = track.bundleID, unseekable.contains(id) { return log("start over: \(id) ignored the last seek") }
        if case .seeking = karaokeRestart { return log("start over: the last move isn't done yet") }
        guard !lyricsDelayed else { return log("start over: the song plays behind itself while Whisper writes its lyrics") }
        guard model.stemsEngaged, !cachedStems else { return seek(to: 0, flash: "0%") }
        if model.shown { model.playFlash = PlayFlash(playing: model.playing, id: (model.playFlash?.id ?? 0) + 1, seek: "0%") }
        guard StemModel.prepared else {
            log("karaoke: the song starts over once the model is ready")
            karaokeRestart = .waitingForModel
            return
        }
        beginKaraokeRestart()
    }

    // MARK: Saving

    /// Where a song is saved from: the file that Muskey Player plays, or another player, which plays the song from
    /// its start to its end while Muskey records it.
    private enum SaveSource: Equatable {
        case file(path: String)
        case player(bundleID: String, song: [String?], seconds: Double)
    }

    private struct SaveJob: Equatable {
        let name: String
        let source: SaveSource
        let changes: SongChanges
        let url: URL
        let choice: SaveChoice
        /// The bits of each sample that a lossless format keeps: 24 for a song of more than 16 bits, 16 otherwise.
        var bits = 16
        var tags = SongTags()
    }

    /// The song being saved, and the last save that failed, for Retry.
    private var saveJob: SaveJob?
    private var failedSave: SaveJob?
    /// The file of the last save, for Show in Finder.
    private var savedURL: URL?
    /// The pill at the top right: a song that opens takes it, and the save shows again once that is done.
    private var openActivity: OpenActivity? {
        didSet { syncOpening() }
    }
    private var saveActivity: OpenActivity? {
        didSet {
            syncActivityPill()
            let saving: SavingState? = switch saveActivity {
            case let .saving(name, progress): SavingState(name: name, progress: progress, left: nil)
            case let .recording(name, left, progress): SavingState(name: name, progress: progress, left: left)
            default: nil
            }
            if model.saving != saving {
                model.saving = saving
                syncActivityPill()
            }
        }
    }
    /// Add Album, in the pill after a song that opens and a save: the album that is being added, or the last one.
    private var albumActivity: OpenActivity? {
        didSet { if albumActivity != oldValue { syncActivityPill() } }
    }
    /// The accurate separation of a song, which shows in the pill under everything else, since it takes many minutes.
    private var accurateActivity: OpenActivity? {
        didSet { if accurateActivity != oldValue { syncActivityPill() } }
    }
    private let accurate = AccurateSeparation.shared
    /// The song whose accurate separation waits for the model to download.
    private var accurateWaiting: String?
    private var albumShown: AlbumJob?
    /// Take Out of Playlist, Add to Playlist and Move to Playlist: the songs that move, or how many moved, and where Show
    /// in Library goes.
    private var songsActivity: OpenActivity? {
        didSet { if songsActivity != oldValue { syncActivityPill() } }
    }
    private var songsShown: URL?
    private var songsMove = 0

    /// What Add to preset did, or why a preset didn't play, in the pill for a few seconds.
    private func showSongsPill(_ activity: OpenActivity) {
        songsMove += 1
        let move = songsMove
        songsActivity = activity
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            if move == self?.songsMove { self?.songsActivity = nil }
        }
    }

    /// Take Out of Playlist (with no `to`), Add to Playlist or Move to Playlist, from the menu of a song list, with its
    /// progress and its result in the pill.
    private func moveSongs(_ files: [URL], names: [String], from: MacAlbum, to: MacAlbum?, action: PlaylistSongs.Action) {
        songsMove += 1
        let move = songsMove
        let name = names.count == 1 ? names.first : nil
        if action == .takeOut { songsActivity = .songsMoving(PlaylistSongs.working(files.count, name: name, playlist: from.title)) }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let library = model.library.libraryAlbums
            let outcome = switch (action, to) {
            case let (.add, to?): await MacPlaylistSongs.add(files, to: to)
            case let (.move, to?): await MacPlaylistSongs.move(files, to: to, library: library)
            default: await MacPlaylistSongs.takeOut(files, of: from, library: library)
            }
            guard move == songsMove else { return }
            let playlist = to?.title ?? from.title
            let moved = outcome.files.count
            songsShown = outcome.files.first
            if moved == 0, outcome.already > 0 {
                songsActivity = .songsMoved("Already in \(PlaylistSongs.quotedSong(playlist))", show: false)
            } else if moved == 0 {
                songsActivity = .songsFailed(PlaylistSongs.failed(outcome.failed, action: action, playlist: playlist))
            } else {
                let done = PlaylistSongs.done(moved, name: moved == files.count ? name : nil, action: action, playlist: playlist)
                songsActivity = .songsMoved(outcome.failed > 0 ? done + ", \(outcome.failed) failed" : done, show: true)
            }
            try? await Task.sleep(for: .seconds(8))
            if move == songsMove { songsActivity = nil }
        }
    }
    /// The link hotkey: the song that it adds, or why it added nothing. It shows before Add Album, whose albums take
    /// minutes, and after a song that opens and a save.
    private var linkActivity: OpenActivity? {
        didSet { if linkActivity != oldValue { syncActivityPill() } }
    }

    private func albumChanged(_ job: AlbumJob) {
        // An album that waits for Keep shows its songs in the tag sheet while they download.
        let waits = MainActor.assumeIsolated { TagEditorApp.albumChanged(job, over: libraryWindow?.isVisible == true ? libraryWindow : nil) }
        // The Downloads view lists every album that is being added, also the ones that the iPhone adds.
        MainActor.assumeIsolated { ActiveDownloads.shared.update(job) }
        if job.cancelled, job.status.done { endedAlbum(job) }
        // An album that the iPhone adds with Hide HUD for phone actions on shows nothing on the Mac.
        guard !job.quiet else { return }
        // An album that waits for the one before it leaves the pill to that one, as `muskey --add` queues several.
        if !job.started, let shown = albumShown, shown !== job, !shown.status.done { return }
        let s = job.status
        let name = s.title ?? "album"
        // Keep shows the songs that it kept. Ctrl-C in `muskey --add` and Delete leave nothing to show.
        if job.cancelled, job.status.done {
            if s.ended == .kept, !job.files.isEmpty {
                albumShown = job
                albumActivity = .albumKept(name: name, songs: job.files.count, inDownloads: !s.synced && job.into == nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                    guard self?.albumShown === job, case .albumKept = self?.albumActivity else { return }
                    self?.albumActivity = nil
                }
            } else if albumShown === job {
                albumActivity = nil
            }
            return
        }
        albumShown = job
        if !s.done, job.sync != nil, job.ending == nil {
            // Sync Now shows that it reads the playlist. A check that started on its own shows only the songs that it
            // downloads, once the playlist is read.
            guard s.total > 0 || job.sync?.notice != true else { return }
            albumActivity = .syncingPlaylist(name: name, songs: s.total, detail: s.total > 0 ? "\(s.completed) of \(s.total)" : nil,
                                             progress: s.progress, finished: s.added)
        } else if !s.done {
            albumActivity = if job.ending != nil {
                // Keep or Delete ends it: its Stop menu has nothing more to stop.
                .addingAlbum(name: name, detail: s.total > 0 ? "\(s.completed) of \(s.total)" : nil, progress: s.progress, stoppable: false)
            } else {
                .addingAlbum(name: name, detail: s.total > 0 ? "\(s.completed) of \(s.total)" : nil, progress: s.progress, finished: s.added)
            }
        } else if s.error != nil {
            albumActivity = .albumFailed(name: name)
        } else if job.sync != nil {
            let songs = (s.tracks ?? []).filter { $0.state == .done || $0.file != nil }.count
            albumActivity = .playlistSynced(name: name, songs: songs)
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                guard self?.albumShown === job, case .playlistSynced = self?.albumActivity else { return }
                self?.albumActivity = nil
            }
        } else {
            // An album that `muskey --add -o` wrote into a folder of its own is neither synced nor in Downloads.
            albumActivity = waits ? .albumWaiting(name: name) : .albumAdded(name: name, inDownloads: !s.synced && job.into == nil, inLibrary: s.skipped)
            // The pill of an album that was added goes away after a while, as the pill of a save does.
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                guard self?.albumShown === job else { return }
                switch self?.albumActivity {
                case .albumAdded, .albumWaiting: self?.albumActivity = nil
                default: break
                }
            }
        }
    }

    /// An add that Keep or Delete ended: Delete closes the album's tag sheet, and Keep takes the songs that it didn't
    /// keep out of it.
    private func endedAlbum(_ job: AlbumJob) {
        guard let ended = job.status.ended else { return }
        MainActor.assumeIsolated {
            guard let sheet = TagSheet.shared.sheet, sheet.kind == .adding(job.id) || sheet.kind == .review(job.id) else {
                if ended == .deleted { TagEditorApp.forgetReview(job.id) }
                return
            }
            if ended == .deleted || job.files.isEmpty {
                TagSheet.shared.close(force: true)
                TagEditorApp.forgetReview(job.id)
                return
            }
            let gone = Set((job.status.tracks ?? []).indices.filter { job.status.tracks?[$0].state == .waiting }.map { "\(job.id)-\($0)" })
            sheet.table.replace(rows: sheet.table.rows.filter { !gone.contains($0.id) })
        }
    }

    /// Set by Cancel, and read by the thread that renders the save, which stops at its next step.
    private var saveCancelled = OSAllocatedUnfairLock(initialState: false)

    /// The changes that a save keeps, nil when the song plays as it is.
    private func saveChanges() -> SongChanges? {
        var changes = SongChanges(semitones: model.shift, speed: currentSpeed)
        if model.stemsEngaged, model.stemsAdjusted {
            changes.stemGains = Stem.allCases.map { model.stemsMuted.contains($0) ? 0 : Float(model.stemVolumes[$0] ?? 1) }
        }
        // A region loop with both ends saves only the region.
        if let loop = model.loop, let end = loop.end, end > loop.start, !loop.coversSong(nowPlaying.track?.duration) { changes.range = loop.start ... end }
        // A recording from the microphone keeps only the parts used for the key, and is saved whole when none is. It
        // can be saved without other changes, since it lives in Muskey's folder until then.
        if let recording = model.recording, recordingPath != nil {
            let parts = recording.regions()
            if !parts.isEmpty { changes.parts = parts }
        }
        return changes.isEmpty && model.recording == nil ? nil : changes
    }

    private func saveSource() -> SaveSource? {
        guard let track = nowPlaying.track else { return nil }
        if track.bundleID == FilePlayer.bundleID { return filePlayer.current.map { .file(path: $0.path) } }
        // Another player has to move the song to its start, the song has to fit in memory, and Muskey has to be allowed
        // to record it.
        guard AudioCapturePermission.granted, model.restartable, let id = track.bundleID, let seconds = track.duration, seconds > 1, seconds <= SongRecorder.maxSeconds
        else { return nil }
        return .player(bundleID: id, song: track.song, seconds: seconds)
    }

    private func syncSavable() {
        let savable = saveChanges() != nil && saveSource() != nil
        guard savable != model.savable else { return }
        model.savable = savable
        updateHoverKeys()
    }

    /// Save Song in the menus, the button on the HUD and ⌘S: asks where to save the song, then renders it with the
    /// changes it plays with now.
    private func saveSong() {
        guard saveJob == nil else { return log("save: a song is being saved already") }
        // The changes are taken at the press, so a change made while the panel is open doesn't go in the file.
        guard let changes = saveChanges(), let source = saveSource() else { return log("save: nothing changed, or the song can't be saved") }
        let title = switch source {
        case let .file(path): filePlayer.current?.title ?? nowPlaying.track?.title ?? ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        case .player: nowPlaying.track?.title ?? "Song"
        }
        let name = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        var caveat: String?
        if case let .player(id, _, _) = source {
            caveat = SongRecorder.hearsPlayerOnly(bundleID: id, pid: nowPlaying.track?.pid) ? SaveCaveat.recorded : SaveCaveat.recordedWithOthers
        }
        // The tags and the cover are taken at the press too, from the song that plays.
        let track = nowPlaying.track
        let tags = SongTags(title: track?.title ?? filePlayer.current?.title, artist: track?.artist, album: track?.album,
                            cover: SongTags.jpeg(nowPlaying.artwork))
        // A lossy file isn't offered bit rates above its own, and a lossless file of 24 bits stays 24 bits.
        var audio: SaveSourceAudio?
        if case let .file(path) = source { audio = SaveSourceAudio.read(URL(fileURLWithPath: path)) }
        let bitRates = SaveChoice.bitRates(upTo: audio?.kbps)
        let bits = audio?.losslessBits ?? 16
        askWhereToSave(fileName(name, changes), caveat: caveat, bitRates: bitRates) { [weak self] url, choice in
            guard let self else { return }
            guard let url, let choice else { return log("save: cancelled") }
            guard saveJob == nil else { return log("save: a song is being saved already") }
            startSave(SaveJob(name: name, source: source, changes: changes, url: url, choice: choice, bits: bits, tags: tags))
        }
    }

    /// `1:02` for a moment of a song, in the name of a saved region.
    private static func minutes(_ seconds: Double) -> String {
        let whole = max(0, Int(seconds.rounded()))
        return String(format: "%d.%02d", whole / 60, whole % 60)
    }

    /// The title, and what changed in parentheses: `Bine (C minor, 0.9x, 1.02–1.34, no vocals)`.
    private func fileName(_ name: String, _ changes: SongChanges) -> String {
        var parts: [String] = []
        if changes.semitones != 0, let base = shiftBase { parts.append(model.shown(base.transposed(by: changes.semitones)).name) }
        if abs(changes.speed - 1) > 0.001 { parts.append(MiniPlayerView.speed(changes.speed) + "x") }
        if let range = changes.range { parts.append("\(Self.minutes(range.lowerBound))–\(Self.minutes(range.upperBound))") }
        if let gains = changes.stemGains {
            let muted = Stem.shown.filter { gains[$0.rawValue] == 0 }, playing = Stem.shown.filter { gains[$0.rawValue] > 0 }
            if muted.isEmpty {
                parts.append("stem volumes")
            } else if playing.count == 1 {
                parts.append("\(playing[0].name.lowercased()) only")
            } else if muted.count <= 2 {
                parts.append("no " + muted.map { $0.name.lowercased() }.joined(separator: " and "))
            } else {
                parts.append("\(playing.count) stems")
            }
        }
        return parts.isEmpty ? name : "\(name) (\(parts.joined(separator: ", ")))"
    }

    /// The panel opens on the last format and bit rate, lowered to the highest of `bitRates` when the song allows less,
    /// and only a choice made in the panel is kept for the next save.
    private func askWhereToSave(_ name: String, caveat: String?, bitRates: [Int], then done: @escaping (URL?, SaveChoice?) -> Void) {
        let panel = NSSavePanel()
        panel.title = "Save Song"
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        var choice = prefs.saveChoice.capped(bitRates)
        var picked = false
        panel.allowedContentTypes = [choice.format.type]
        panel.nameFieldStringValue = "\(name).\(choice.format.fileExtension)"
        let pick = { (new: SaveChoice) in
            choice = new
            picked = true
            panel.allowedContentTypes = [new.format.type]
            panel.nameFieldStringValue = ((panel.nameFieldStringValue as NSString).deletingPathExtension as NSString)
                .appendingPathExtension(new.format.fileExtension) ?? name
        }
        let accessory = NSHostingView(rootView: SaveAccessory(choice: choice, bitRates: bitRates, caveat: caveat, picked: pick))
        accessory.frame.size = accessory.fittingSize
        panel.accessoryView = accessory
        // `--save-pick wav` or `--save-pick mp3-320` picks a format a second after the panel opens, as the Format row
        // does: macOS draws the panel in a service process, which takes neither posted clicks nor accessibility.
        if let test = Self.stringOption("--save-pick").flatMap(SaveChoice.init(argument:)) {
            let timer = Timer(timeInterval: 1, repeats: false) { [weak self] _ in
                pick(test.capped(bitRates))
                self?.log("save: picked \(choice.name) for the test, the name reads \(panel.nameFieldStringValue)", .debug)
            }
            RunLoop.main.add(timer, forMode: .common)
        }
        showInFront(panel) { [weak self] saved in
            guard saved, let url = panel.url else { return done(nil, nil) }
            if picked { self?.prefs.saveChoice = choice }
            done(url, choice)
        }
    }

    private func retrySave() {
        guard let job = failedSave, saveJob == nil else { return }
        startSave(job)
    }

    /// Renders the song on a thread of its own, into a temporary file that replaces the chosen one once it is whole.
    /// A song from another player is recorded first, as it plays from its start to its end.
    private func startSave(_ job: SaveJob, recorded: StereoAudio? = nil) {
        saveJob = job
        failedSave = nil
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        saveCancelled = cancelled
        if case .player = job.source, recorded == nil { return startRecording(job) }
        saveActivity = .saving(name: job.name, progress: 0)
        let changes = job.changes
        log(String(format: "save: %@ as %@, %+d semitones, %.0f%% tempo%@%@%@%@", job.name, job.choice.name, changes.semitones, changes.speed * 100,
                   changes.stemGains == nil ? "" : ", stems \(changes.stemGains!.map { String(format: "%.2f", $0) }.joined(separator: " "))",
                   changes.range.map { String(format: ", from %.2f s to %.2f s", $0.lowerBound, $0.upperBound) } ?? "",
                   changes.parts.map { parts in String(format: ", %d parts of %.1f s", parts.count, parts.reduce(0) { $0 + $1.upperBound - $1.lowerBound }) } ?? "",
                   job.tags.cover == nil ? ", no cover" : ", with the cover"))
        // With the stems separated for the output too, the separation of the whole song leaves them half of the time.
        let live = model.stemsEngaged
        let started = Date()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var shown = -1
            let report = { (part: Double) -> Bool in
                let percent = Int(part * 100)
                if percent != shown {
                    shown = percent
                    DispatchQueue.main.async {
                        guard let self, self.saveJob == job else { return }
                        self.saveActivity = .saving(name: job.name, progress: part)
                    }
                }
                return !cancelled.withLock { $0 }
            }
            let temporary = FileManager.default.temporaryDirectory.appending(path: "Muskey save \(UUID().uuidString).\(job.choice.format.fileExtension)")
            defer { try? FileManager.default.removeItem(at: temporary) }
            do {
                let audio: StereoAudio
                var path: String?
                var changes = changes
                if let recorded {
                    audio = recorded
                    // A recording holds the region alone already.
                    changes.range = nil
                } else if case let .file(file) = job.source {
                    // A song longer than an hour is read only around the region, and the cached stems of the whole
                    // song don't line up with that part.
                    let part = try SongRender.read(URL(fileURLWithPath: file), around: changes.range)
                    audio = part.audio
                    changes = changes.shifted(by: part.offset)
                    path = part.offset > 0 || part.audio.seconds < part.seconds - 1 ? nil : file
                } else {
                    throw SaveError(message: "The song has no file")
                }
                let rendered = try SongRender.render(audio, changes: changes, path: path, live: { live }) { report($0 * 0.95) }
                try SongRender.write(rendered, as: job.choice, bits: job.bits, to: temporary, tags: job.tags) { report(0.95 + $0 * 0.05) }
                // Cancel in the last moment of the write leaves no file either.
                if cancelled.withLock({ $0 }) { throw CancellationError() }
                if FileManager.default.fileExists(atPath: job.url.path) { try FileManager.default.removeItem(at: job.url) }
                try FileManager.default.moveItem(at: temporary, to: job.url)
                DispatchQueue.main.async { self?.saveFinished(job, error: nil, seconds: Date().timeIntervalSince(started), length: rendered.seconds) }
            } catch {
                DispatchQueue.main.async { self?.saveFinished(job, error: error, seconds: Date().timeIntervalSince(started), length: 0) }
            }
        }
    }

    /// A song from another player, recorded for Save Song: the player pauses, moves the song to its start and plays
    /// it, and the recording ends at the song's length. A pause, a seek or another song ends it with a failure, which
    /// Retry starts over.
    private final class SongRecording {
        /// Learning the move that the player takes, while the song plays, then the pause, the move sent while paused
        /// (which a paused player reports no position for), and the song playing from its start.
        enum Phase { case learning, pausing, moving, playing }
        let job: SaveJob
        let recorder: SongRecorder
        var phase = Phase.pausing
        var since = Date()
        var timer: Timer?

        init(job: SaveJob, recorder: SongRecorder) {
            self.job = job
            self.recorder = recorder
        }

        /// Where the recording starts in the song, and how long it runs: the region loop, or the whole song.
        var start: Double { job.changes.range?.lowerBound ?? 0 }
        var length: Double {
            guard case let .player(_, _, seconds) = job.source else { return 0 }
            return job.changes.range.map { $0.upperBound - $0.lowerBound } ?? seconds
        }
    }

    private var songRecording: SongRecording?

    private func startRecording(_ job: SaveJob) {
        // The player moves under a slowed song, which would stop the recording, so the song plays as it is while it is
        // recorded, and the save slows it down. The slowing comes back after the save.
        guard case let .player(id, _, _) = job.source, let track = nowPlaying.track, track.bundleID == id else {
            return saveFinished(job, error: SaveError(message: "The song isn't playing anymore"), seconds: 0, length: 0)
        }
        if slow.active {
            speedBeforeRecording = slow.speed
            slow.stop("the song is recorded for a save")
        }
        let recorder = SongRecorder(bundleID: id, pid: track.pid)
        let recording = SongRecording(job: job, recorder: recorder)
        songRecording = recording
        updateWatching(shown: model.shown)
        saveActivity = .recording(name: job.name, left: Self.clock(recording.length))
        log("save: recording \(job.name) from \(recorder.playerOnly ? id + " alone" : "every app but Muskey")")
        recording.timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.checkRecording() }
        guard Self.forcedSeekPath == nil, seekPaths[id] == nil else {
            if track.playing { nowPlaying.play(false) }
            return checkRecording()
        }
        // A paused player gives no position to check a move against, so the move that this player takes is learned
        // while the song plays, from its start.
        recording.phase = .learning
        if !track.playing { nowPlaying.play(true) }
        movePlayer(track, to: recording.start) { [weak self] moved in
            guard let self, songRecording === recording else { return }
            guard moved else { return endRecording(error: SaveError(message: "The player didn't move the song to its start")) }
            recording.phase = .pausing
            recording.since = Date()
            nowPlaying.play(false)
        }
    }

    /// Sends a move through the path that moved the song in this player before, without checking it.
    private func sendMove(_ track: NowPlaying.Track, to target: Double) {
        guard let id = track.bundleID, id != FilePlayer.bundleID else {
            return track.bundleID == FilePlayer.bundleID ? filePlayer.seek(target) : nowPlaying.seek(to: target)
        }
        switch Self.forcedSeekPath ?? seekPaths[id] ?? .elapsed {
        case .elapsed: nowPlaying.seek(to: target)
        case .command: if let pid = track.pid { nowPlaying.seek(to: target, pid: pid) } else { nowPlaying.seek(to: target) }
        case .script: PlayerScript.seek(id, to: target) { _ in }
        }
    }

    /// Steps the recording on, from the reports of the player and a timer.
    private func checkRecording() {
        guard let recording = songRecording, case let .player(_, song, _) = recording.job.source else { return }
        let track = nowPlaying.track
        let waited = Date().timeIntervalSince(recording.since)
        switch recording.phase {
        case .learning:
            break
        case .pausing:
            // The player stopped, or didn't answer within 3 seconds: the recording starts, then the song moves.
            guard track?.playing == false || waited > 3, let track else { return }
            do {
                try recording.recorder.start()
            } catch {
                return endRecording(error: SaveError(message: "The song can't be recorded: \(error)"))
            }
            recording.phase = .moving
            recording.since = Date()
            sendMove(track, to: recording.start)
        case .moving:
            // The player had a moment to take the move. A song that stayed where it was ends the recording below, once
            // it plays.
            guard waited > 0.6 else { return }
            recording.phase = .playing
            recording.since = Date()
            nowPlaying.play(true)
        case .playing:
            let rate = recording.recorder.rate, frames = recording.recorder.frames, target = Int(recording.length * rate)
            if frames >= target { return endRecording(error: nil) }
            // Another song: a recording that is all but done keeps what it has.
            if let track, track.song != song {
                return frames >= target - Int(2 * rate) ? endRecording(error: nil)
                    : endRecording(error: SaveError(message: "Another song started"))
            }
            if waited > 10, !recording.recorder.heard { return endRecording(error: SaveError(message: "Nothing was heard from the player")) }
            // A pause stops the recording, and the save keeps the part recorded until then.
            if waited > 2, track?.playing == false {
                log("save: the song was paused, saving the part recorded so far")
                return endRecording(error: nil, partial: true)
            }
            // A seek moves the player away from the recording, which counts the song from its first sound.
            if recording.recorder.heard, let position = track?.position(at: Date()), abs(position - recording.start - Double(frames) / rate) > 4 {
                return endRecording(error: SaveError(message: String(format: "The song moved to %.0f s", position)))
            }
            saveActivity = .recording(name: recording.job.name, left: Self.clock(Double(target - frames) / rate), progress: Double(frames) / Double(max(1, target)))
        }
    }

    /// Ends the recording of a song from another player. `partial` saves the part recorded so far, without the silence
    /// after it, and `cancelled` saves nothing.
    private func endRecording(error: Error?, partial: Bool = false, cancelled: Bool = false) {
        guard let recording = songRecording, case .player = recording.job.source else { return }
        recording.timer?.invalidate()
        songRecording = nil
        updateWatching(shown: model.shown)
        if let speed = speedBeforeRecording {
            speedBeforeRecording = nil
            DispatchQueue.main.async { [weak self] in
                self?.syncSpeed()
                self?.playSpeed(speed)
            }
        }
        var audio = recording.recorder.stop(frames: Int(recording.length * recording.recorder.rate))
        if cancelled { return }
        if let error { return saveFinished(recording.job, error: error, seconds: 0, length: 0) }
        if partial {
            audio = audio.trimmingSilentEnd()
            guard audio.seconds >= 1 else { return saveFinished(recording.job, error: SaveError(message: "Nothing was recorded yet"), seconds: 0, length: 0) }
        }
        log(String(format: "save: recorded %.1f s of %@ at %.0f Hz", audio.seconds, recording.job.name, audio.rate))
        startSave(recording.job, recorded: audio)
    }

    /// Cancel on the HUD while a song is saved: a recording stops, a render stops at its next step, and no file is
    /// written.
    private func cancelSave() {
        guard let job = saveJob else { return }
        log("save: \(job.name) cancelled")
        saveCancelled.withLock { $0 = true }
        if songRecording != nil { endRecording(error: nil, cancelled: true) }
        saveJob = nil
        saveActivity = nil
    }

    /// Stop and Save on the HUD while a song from another player is recorded: the save keeps the part recorded so far.
    /// Before the song plays from its start, nothing is recorded, and it cancels.
    private func stopSave() {
        guard let recording = songRecording else { return }
        guard recording.phase == .playing else { return cancelSave() }
        log("save: stopped, saving the part recorded so far")
        endRecording(error: nil, partial: true)
    }

    /// `2:15` for the time left.
    private static func clock(_ seconds: Double) -> String {
        let whole = max(0, Int(seconds.rounded(.up)))
        return String(format: "%d:%02d left", whole / 60, whole % 60)
    }

    private func saveFinished(_ job: SaveJob, error: Error?, seconds: Double, length: Double) {
        guard saveJob == job else { return }
        saveJob = nil
        if let error {
            log("save: \(job.name) failed: \(error.localizedDescription)", .error)
            failedSave = job
            saveActivity = .saveFailed(name: job.name)
            return
        }
        log(String(format: "save: wrote %@ (%.1f s of song) in %.1f s", job.url.lastPathComponent, length, seconds))
        savedURL = job.url
        saveActivity = .saved(name: job.name)
        // The pill of a finished save goes away by itself after a while.
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            // A later save that finished meanwhile keeps its pill for its own 8 seconds.
            if case .saved = self?.saveActivity, self?.savedURL == job.url { self?.saveActivity = nil }
        }
    }

    /// Seeks are instant only while nothing plays behind the song: with the stems separated live, a seek would wait
    /// for them again under a countdown, and the lyrics delay would start over. A song in Muskey Player with its stems
    /// in the cache seeks at once with the stems on, since the stems of the new place are there already.
    private func syncSeekable() {
        let track = nowPlaying.track
        let ignored = track?.bundleID.map(unseekable.contains) ?? false
        let restartable = track?.title?.isEmpty == false && !ignored && !lyricsDelayed
        // Stems separated as the song plays don't stop a seek: it goes through the start over, which separates the new
        // place before the stems step back to it.
        let seekable = restartable
        let seekOff = lyricsDelayed ? "Seeking is off while the lyrics are transcribed" : ignored ? "Seeking is off for this player" : "Seeking is off"
        if model.seekOff != seekOff { model.seekOff = seekOff }
        guard seekable != model.seekable || restartable != model.restartable else { return }
        model.restartable = restartable
        model.seekable = seekable
        if Self.logKeys { log("seek keys \(seekable ? "on" : "off")", .debug) }
        updateHoverKeys()
    }

    /// The octave choice that last judged the remembered tempos, as `WebLibrary` judges the tempos of its tags (2 keeps
    /// them at 58 BPM or faster).
    private static let rememberedTempoCheck = 2

    /// Judges again, once, the octave of the tempos that listens remembered before the octave choice read whole songs,
    /// for the songs that the music folders hold: the remembered tempo's half, itself or its double, from the song's
    /// file. Songs that only other players have keep their tempo.
    private func checkRememberedTempos() {
        let defaults = UserDefaults.standard
        guard defaults.integer(forKey: "rememberedTempoCheck") < Self.rememberedTempoCheck, prefs.rememberKeys else { return }
        let songs = keyCache.songs.filter { $0.bpm != nil }
        Task { @MainActor [weak self] in
            var changed = 0
            for song in songs {
                guard let bpm = song.bpm,
                      let path = await WebLibrary.shared.file(title: song.title, artist: song.artist, album: song.album, duration: nil)
                else { continue }
                let url = URL(fileURLWithPath: path)
                let found = await Task.detached(priority: .background) { await PerceivedTempo.estimate(file: url, detected: bpm) }.value
                guard let self, let found, abs(found.bpm / bpm - 1) > 0.01 else { continue }
                keyCache.replaceBPM(found.bpm, for: song.id)
                changed += 1
            }
            defaults.set(Self.rememberedTempoCheck, forKey: "rememberedTempoCheck")
            self?.log("tempo: checked the octave of \(songs.count) remembered tempos, \(changed) changed")
        }
    }

    /// Deletes the cached stems and the songs downloaded from links that weren't played for the period in Settings >
    /// General > Cache. The song in Muskey Player and its stems stay, however long it has been playing.
    private func sweepCaches() {
        let age = prefs.cacheCleanup.rawValue
        guard age > 0 else { return }
        let playing = filePlayer.current?.path
        Self.cacheSweepQueue.async { [weak self] in
            var kept: Set<String> = []
            if let playing {
                kept.insert(playing)
                if let stems = StemsCache.url(for: playing) { kept.formUnion([stems.path, stems.appendingPathExtension("partial").path]) }
            }
            let stems = StemsCache.sweep(olderThan: age, keeping: kept)
            let songs = LinkCache().sweep(olderThan: age, keeping: kept)
            let recordings = RecordingStore.sweep(olderThan: age, keeping: kept)
            guard stems + songs + recordings > 0 else { return }
            DispatchQueue.main.async { self?.log("cache cleanup: deleted \(stems) stems files, \(songs) downloaded songs and \(recordings) recordings") }
        }
    }

    private func seek(by seconds: Double) {
        guard let track = nowPlaying.track else { return }
        let pending = seekTarget.flatMap { $0.song == track.song && Date().timeIntervalSince($0.at) < 2 ? $0.seconds : nil }
        guard let base = pending ?? track.position(at: Date()) else { return log("seek: the player gives no position for the song") }
        seek(to: base + seconds, flash: seconds < 0 ? "gobackward.5" : "goforward.5")
    }

    private func seek(toFraction fraction: Double) {
        guard let duration = nowPlaying.track?.duration, duration > 0 else { return log("seek: the player gives no length for the song") }
        seek(to: duration * fraction, flash: "\(Int((fraction * 100).rounded()))%")
    }

    /// Moves the song that plays to `seconds` and flashes the record with `flash`, a percent or an SF Symbol.
    private func seek(to seconds: Double, flash: String) {
        guard let track = nowPlaying.track, track.title?.isEmpty == false else { return }
        guard model.seekable else { return log("seek: not now, the player ignores seeks or the lyrics delay would start over") }
        // A save moves the player to the song's start and records it from there.
        guard songRecording == nil else { return log("seek: not while the song is recorded for a save") }
        let target = max(0, min(seconds, (track.duration ?? .infinity) - 1))
        seekTarget = (track.song, target, Date())
        log(String(format: "seek to %.1f s", target))
        // A recording plays the part that the song was moved into, also when it was moved while paused.
        if let recording = model.recording, playsInFilePlayer {
            auditioning = recording.leftOut(at: target)
            if let auditioning { log(String(format: "recording: playing the part from %.1f to %.1f s that isn't used for the key", auditioning.lowerBound, auditioning.upperBound)) }
        }
        if model.shown { model.playFlash = PlayFlash(playing: model.playing, id: (model.playFlash?.id ?? 0) + 1, seek: flash) }
        // The output goes quiet until the stems of the new place play, a moment after the player moves the song.
        if model.stemsEngaged, cachedStems { pitch.cachedSeek(to: target) }
        // Stems separated as the song plays start over at the new place: the output dips, the player moves the song,
        // and the stems step back to it once its first part is separated. Before the model is ready, nothing was
        // separated yet, and the song moves as it is.
        if model.stemsEngaged, !cachedStems, StemModel.prepared {
            showSeekWait(from: track.position(at: Date()) ?? target, to: target)
            return beginKaraokeRestart(to: target)
        }
        moveSong(track, to: target)
    }

    /// The time bar and the waveform travel to the place of a seek and pulse until the stems of that place play, or
    /// until the wait clearly ran over.
    private func showSeekWait(from: Double, to: Double) {
        let wait = SeekWait(from: from, to: to, started: Date(), expected: Self.stemsWait + 0.75)
        model.seekWait = wait
        DispatchQueue.main.asyncAfter(deadline: .now() + wait.expected + 10) { [weak self] in
            if self?.model.seekWait == wait { self?.model.seekWait = nil }
        }
    }

    /// Moves the song that is heard: through the slowed stream while it is slowed down, which jumps to the move.
    private func moveSong(_ track: NowPlaying.Track, to target: Double, done: ((Bool) -> Void)? = nil) {
        guard slow.active, track.bundleID != FilePlayer.bundleID else { return movePlayer(track, to: target, done: done) }
        slow.moved(track, to: target)
        done?(true)
    }

    /// Moves the song in the player of `track` to `target` seconds. Players differ in the seek they take, so the first
    /// seek in a player sets the elapsed time that Now Playing shows, and when the song didn't move 2.5 seconds later,
    /// it sends the seek command to the player's process, then sets the time through the player's AppleScript, which
    /// asks for the Automation permission the first time. The path that moved the song is kept for the player's next
    /// seeks, and a player that took none goes in `unseekable`. `done` gets whether the song moved.
    private func movePlayer(_ track: NowPlaying.Track, to target: Double, path: SeekPath? = nil, done: ((Bool) -> Void)? = nil) {
        guard let id = track.bundleID, id != FilePlayer.bundleID else {
            if track.bundleID == FilePlayer.bundleID { filePlayer.seek(target) } else { nowPlaying.seek(to: target) }
            done?(true)
            return
        }
        let path = path ?? Self.forcedSeekPath ?? seekPaths[id] ?? .elapsed
        let asked = Date()
        let before = track.position(at: asked)
        seekCheck?.cancel()
        seekCheck = nil
        // Checks where the song is a while after the move was sent, and tries the next path when it stayed.
        func check(_ sent: Date, tries: Int = 0) {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                guard let now = nowPlaying.player, now.song == track.song else {
                    log(nowPlaying.player == nil ? "seek: nothing plays, the move is over"
                        : "seek: another song plays (\(nowPlaying.player?.label ?? "")), the move is over")
                    return done?(false) ?? ()
                }
                guard let position = now.position(at: Date()) else {
                    // Music leaves the time out of its report right after a move, until the next report.
                    if tries < 3 { return check(sent, tries: tries + 1) }
                    log("seek: the player gives no position (elapsed \(now.elapsed.map { String($0) } ?? "none"), rate \(now.rate.map { String($0) } ?? "none")), the move is over")
                    return done?(false) ?? ()
                }
                let rate = now.playing ? now.rate ?? 1 : 0
                if abs(position - (target + Date().timeIntervalSince(sent) * rate)) <= 2 {
                    log("seek: \(id) moved the song through the \(path.name)")
                    seekPaths[id] = path
                    return done?(true) ?? ()
                }
                // A player that ignored the seek is still near where the song would have been without it.
                guard let before, abs(position - (before + Date().timeIntervalSince(asked) * rate)) < 1.5 else {
                    log(String(format: "seek: the song is at %.1f s, neither where it was nor where it was sent", position), .notice)
                    return done?(false) ?? ()
                }
                if Self.forcedSeekPath == nil, let next = path.next(for: id) {
                    log("seek: \(id) left the song where it was after the \(path.name), trying the \(next.name)")
                    return movePlayer(now, to: target, path: next, done: done)
                }
                unseekable.insert(id)
                log("seek: \(id) left the song where it was", .notice)
                syncSeekable()
                done?(false)
            }
            seekCheck = work
            DispatchQueue.main.asyncAfter(deadline: .now() + (tries == 0 ? 2.5 : 1.5), execute: work)
        }
        if Self.ignoredSeekPaths.contains(path), path != .script {
            log("seek: nothing sent through the \(path.name), for the test", .debug)
            return check(asked)
        }
        switch path {
        case .elapsed:
            nowPlaying.seek(to: target)
            check(asked)
        case .command:
            guard let pid = track.pid else {
                log("seek: Now Playing gives no process for \(id)", .notice)
                return path.next(for: id).map { movePlayer(track, to: target, path: $0, done: done) } ?? (done?(false) ?? ())
            }
            nowPlaying.seek(to: target, pid: pid)
            check(asked)
        case .script:
            log("seek: asking \(id) through AppleScript")
            PlayerScript.seek(id, to: target) { [weak self] outcome in
                guard let self else { return }
                switch outcome {
                case .sent:
                    check(Date())
                case .refused:
                    log("seek: Automation for \(id) isn't allowed", .error)
                    unseekable.insert(id)
                    syncSeekable()
                    done?(false)
                case let .failed(reason):
                    log("seek: \(reason)", .error)
                    unseekable.insert(id)
                    syncSeekable()
                    done?(false)
                }
            }
        }
    }

    /// The keys that change the key: Delete, the arrows and the letters, with Shift for a sharp or a flat and Option
    /// for the other mode. The key row and karaoke take them.
    private func handlePitchKey(_ code: Int, shift: Bool, option: Bool) -> Bool {
        // The card's ring only shows outside karaoke, which has the key row.
        let ring = model.card && !model.lyricsFocus
        switch code {
        case kVK_Delete: change(to: 0, relative: false)
        // The row steps a semitone, and the single card steps around its ring of keys, clockwise for →.
        case kVK_LeftArrow: change(to: ring ? FifthsRing.step(from: model.shift, by: -1) : model.shift - 1)
        case kVK_RightArrow: change(to: ring ? FifthsRing.step(from: model.shift, by: 1) : model.shift + 1)
        // An octave either way, as long as it stays within an octave of the original.
        case kVK_DownArrow where model.shift - 12 >= Shift.range.lowerBound: change(to: model.shift - 12)
        case kVK_UpArrow where model.shift + 12 <= Shift.range.upperBound: change(to: model.shift + 12)
        case kVK_DownArrow, kVK_UpArrow: break
        default:
            guard let letter = Self.letters[code], model.key != nil else { return false }
            // Holding a letter picks the key in the other mode, as Option does, in place of the key that the press picked.
            // A press keeps the mode that the keys are named in, so the hold finds the same mode as the press did.
            if holdable, !option {
                pressOrHold(code, press: { pickLetter(letter, shift: shift, option: false) },
                            hold: { [weak self] in self?.pickLetter(letter, shift: shift, option: true) })
            } else {
                pickLetter(letter, shift: shift, option: option)
            }
        }
        return true
    }

    /// A letter picks a key in the mode that the row shows, which is the other mode after a key was picked in it, and
    /// Option picks one in the mode that it hides. A letter with no sharp or flat key in that mode does nothing with
    /// Shift.
    private func pickLetter(_ letter: Character, shift: Bool, option: Bool) {
        guard let key = model.key else { return }
        let other = option != model.relative
        let minor = other ? !key.minor : key.minor
        guard let pitchClass = DetectedKey.pitchClass(letter: letter, accidental: shift, minor: minor) else { return }
        change(to: key.shift(to: DetectedKey(pitchClass: pitchClass, minor: minor)), relative: other)
    }

    /// A key pressed over a result or a listen opens the picker first, so the HUD stays up with the change.
    /// `relative` names the keys in the other mode, and nil keeps the mode that they are named in.
    private func change(to semitones: Int, relative: Bool? = nil) {
        guard model.pending == nil else { return }
        if !model.picking { pickKey() }
        setShift(semitones, relative: relative)
    }

    /// Folds the lock again after K, when no second key came in time.
    private var lockChordTimer: Timer?

    /// K opens the lock for a second key: K, T or I toggles one of the locks. Each of them gives the next one the same
    /// time, so K T I turns on two locks.
    private func openLockChord() {
        lockChordTimer?.invalidate()
        lockChordTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { [weak self] _ in
            DispatchQueue.main.async { self?.closeLockChord() }
        }
        guard !model.lockChord else { return }
        model.lockChord = true
        updateHoverKeys()
    }

    private func closeLockChord() {
        lockChordTimer?.invalidate()
        lockChordTimer = nil
        guard model.lockChord else { return }
        model.lockChord = false
        updateHoverKeys()
    }

    /// Lock Key in the HUD, K K, the menu and the phone: the key that is heard now is the one every next song gets.
    private func toggleKeep() {
        if !model.picking, state != .idle { pickKey() }
        if keptKey == nil {
            let base = state == .idle ? shiftBase : model.key ?? shiftBase
            guard let base else { return log("no key to lock yet") }
            keptKey = model.shown(base.transposed(by: model.shift))
            log("locking \(keptKey!.name) for the next songs")
        } else {
            keptKey = nil
            follow = nil
            model.pending = nil
            log("not locking a key for the next songs")
            if !pitchWanted, !model.picking, pitch.running { pitch.stopSmoothly { [self] in logShift() } }
        }
    }

    /// Lock Tempo in the HUD, K T, the menu and the phone: the tempo that plays now is the one every next song gets.
    private func toggleKeepTempo() {
        if !model.picking, state != .idle { pickKey() }
        keepTempo(keptSpeed == nil)
    }

    private func keepTempo(_ on: Bool) {
        guard on != (keptSpeed != nil) else { return }
        keptSpeed = on ? currentSpeed : nil
        log(on ? String(format: "locking the tempo at %.0f%% for the next songs", currentSpeed * 100) : "not locking the tempo for the next songs")
    }

    /// Lock Instruments in the HUD, K I, the menu and the phone: the instruments as they play now are the ones
    /// every next song gets.
    private func toggleKeepInstruments() {
        if !model.picking, state != .idle { pickKey() }
        keepInstruments(keptStems == nil)
    }

    private func keepInstruments(_ on: Bool) {
        guard on != (keptStems != nil) else { return }
        keptStems = on ? KeptStems(muted: model.stemsMuted, volumes: model.stemVolumes) : nil
        log(on ? "locking the instruments for the next songs (\(model.stemsMuted.count) muted, \(model.stemVolumes.count) at another volume)"
            : "not locking the instruments for the next songs")
    }

    /// A change of the instruments by a person while Lock Instruments is on is the one that the next songs get.
    private func syncKeptStems() {
        guard keptStems != nil, !applyingKept else { return }
        keptStems = KeptStems(muted: model.stemsMuted, volumes: model.stemVolumes)
    }

    /// The locks from the `muskey` tool and the web remote. An error when there is no key to lock yet.
    @MainActor private func setKeeps(key: Bool?, tempo: Bool?, instruments: Bool?) -> String? {
        if let tempo { keepTempo(tempo) }
        if let instruments { keepInstruments(instruments) }
        if let key, key != (keptKey != nil) {
            toggleKeep()
            if key, keptKey == nil { return "no key to lock yet" }
        }
        return nil
    }

    /// What the tool prints after it changed the locks.
    private var keptMessage: String {
        let kept = [keptKey.map { "the key (\($0.name))" }, keptSpeed.map { String(format: "the tempo (%.0f%%)", $0 * 100) },
                    keptStems == nil ? nil : "the instruments"].compactMap { $0 }
        guard let last = kept.last else { return "Not locking the key, the tempo or the instruments for the next songs" }
        return "Locking \(kept.count == 1 ? last : kept.dropLast().joined(separator: ", ") + " and " + last) for the next songs"
    }

    /// Lock Tempo and Lock Instruments on a song that starts playing: the kept tempo and instruments win over the ones
    /// that the last song played with. With both off, a new song plays on at the last song's tempo and with its
    /// instruments, as it always did. Lock Key runs in `songChanged`, which waits for the new song's key.
    /// A song change never asks for System Audio Recording, so another app's song only gets them with it granted. Muskey
    /// Player's song gets them either way.
    private func applyKept() {
        if keptSkipped {
            guard nowPlaying.player?.bundleID != FilePlayer.bundleID else { return log("the iPhone app sets the changes of this song", .debug) }
            keptSkipped = false
        }
        if let speed = keptSpeed, speed != currentSpeed, model.speedAdjustable, playsInFilePlayer || AudioCapturePermission.granted {
            log(String(format: "the new song plays at the kept tempo of %.0f%%", speed * 100))
            playSpeed(speed)
        }
        if let stems = keptStems, model.stemsAvailable, stems.muted != model.stemsMuted || stems.volumes != model.stemVolumes {
            guard stemsAllowed else { return log("no kept instruments without system audio recording", .notice) }
            log("the new song plays with the kept instruments")
            applyingKept = true
            defer { applyingKept = false }
            if stems.volumes != model.stemVolumes {
                model.stemVolumes = stems.volumes
                pitch.stemVolumes = stems.volumes
            }
            if stems.muted != model.stemsMuted {
                setStems(stems.muted)
            } else {
                engageStems(model.stemsAdjusted || (model.shown && model.stemsEngaged))
                refreshStatus()
            }
            if pitchWanted, !pitch.running { startPitch() }
        }
    }

    /// The corner button and the S key: the single card or the wide layout, remembered for the next launch.
    private func toggleLayout() { setLayout(card: !model.card) }

    /// Keys 1 to 7 for the stems in the order that the HUD shows them (7 with the winds model).
    /// The number keys of the stems: the first nine reach the stems of the accurate separation too.
    private static let stemKeys = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]

    /// Keys 1 to 9 mute a stem or play it again, held or with Option they play only that stem, pressed twice they set
    /// it back to playing at 100%, and 0 plays every stem. V fades the vocals out or back in, in every layout.
    private func handleStemKey(_ code: Int, option: Bool) -> Bool {
        guard model.stemsAvailable else { return false }
        if code == kVK_ANSI_0 {
            playAllStems()
        } else if code == kVK_ANSI_V, !option {
            toggleVocals()
        } else if let index = Self.stemKeys.firstIndex(of: code), index < Stem.shown.count {
            let stem = Stem.shown[index]
            if option {
                toggleStem(stem, solo: true)
            } else if holdable {
                // A press fades a stem out over as long as V fades the vocals, so a hold that plays the stem alone
                // catches it halfway down instead of after a gap.
                let muted = model.stemsMuted
                pressOrHold(code, press: { pressStem(stem, fade: true) }, hold: { [weak self] in
                    self?.lastStemPress = nil
                    self?.soloStem(stem, from: muted)
                })
            } else {
                pressStem(stem)
            }
        } else {
            return false
        }
        return true
    }

    /// The last press of a stem's number key, or click on its circle, for a second one that sets the stem back.
    private var lastStemPress: (stem: Stem, at: Date)?

    /// A press of a stem's number key or a click on its circle mutes it or plays it again. A second one within the
    /// double-click interval of macOS plays it at 100%, as a double tap does on the phone.
    private func pressStem(_ stem: Stem, fade: Bool = false) {
        if let last = lastStemPress, last.stem == stem, Date().timeIntervalSince(last.at) < NSEvent.doubleClickInterval {
            lastStemPress = nil
            return resetStem(stem)
        }
        lastStemPress = (stem, Date())
        var muted = model.stemsMuted
        if muted.contains(stem) { muted.remove(stem) } else { muted.insert(stem) }
        setStems(muted, fade: fade && muted.contains(stem))
    }

    /// The stem plays alone, or every stem plays again when it already played alone before the press of its key.
    private func soloStem(_ stem: Stem, from muted: Set<Stem>) {
        let others = Set(Stem.allCases).subtracting([stem])
        setStems(muted == others ? [] : others)
    }

    /// A stem plays again at 100%, and the others stay as they are.
    private func resetStem(_ stem: Stem) {
        log("\(stem.name) plays at 100%")
        if model.stemVolumes[stem] != nil { setStemVolume(stem, 1) }
        setStems(model.stemsMuted.subtracting([stem]))
    }

    /// Option on a stem that already plays alone brings every stem back.
    private func toggleStem(_ stem: Stem, solo: Bool) {
        var muted = model.stemsMuted
        if solo {
            let others = Set(Stem.allCases).subtracting([stem])
            muted = muted == others ? [] : others
        } else if muted.contains(stem) {
            muted.remove(stem)
        } else {
            muted.insert(stem)
        }
        setStems(muted)
    }

    /// Play all, 0 and the menu: every stem plays again, at the volume of the others.
    private func playAllStems() {
        if !model.stemVolumes.isEmpty {
            model.stemVolumes = [:]
            pitch.stemVolumes = [:]
            log("every stem at its own volume")
        }
        if model.stemsMuted.isEmpty {
            syncKeptStems()
            engageStems(model.shown && model.stemsEngaged)
            syncPlayerStems()
            refreshStatus()
        } else {
            setStems([])
        }
    }

    /// A scroll over a stem sets its volume. Like a mute, it plays the stems in place of the song, and picks the key
    /// so that the HUD stays up with the change.
    private func setStemVolume(_ stem: Stem, _ volume: Double) {
        guard model.stemsAvailable else { return }
        guard stemsAllowed else { return withCapture(.stems) { [self] in setStemVolume(stem, volume) } }
        if !model.picking, model.shown { pickKey() }
        model.stemsFailed = false
        let adjusted = model.stemsAdjusted
        model.stemVolumes[stem] = volume == 1 ? nil : volume
        pitch.stemVolumes = model.stemVolumes
        engageStems(model.stemsAdjusted || (model.shown && model.stemsEngaged))
        // A scroll changes the volume a percent at a time, and the menu bar only shows whether any instrument is
        // changed, so the menu and the chords are left alone until that changes.
        if adjusted != model.stemsAdjusted {
            refreshStatus()
        } else {
            syncSavable()
            syncPauseStop()
        }
        syncKeptStems()
        if pitchWanted, !pitch.running { startPitch() }
    }

    /// The stems that last played apart, for Retry after a failure.
    private var lastMutedStems: Set<Stem> = []

    /// Plays every stem but the muted ones. The pitch change runs while any stem is muted, so the HUD opens the picker
    /// and keeps up with the change, the way it does for a key. With every stem playing again, the stems keep playing
    /// while the HUD shows them, so muting another one is instant; the song as it plays comes back when the HUD closes.
    /// `fade` for the vocals of karaoke and of V, which fade out and back in; keys and clicks mute a stem at once.
    private func setStems(_ muted: Set<Stem>, fade: Bool = false) {
        guard model.stemsAvailable || muted.isEmpty, muted != model.stemsMuted else { return }
        guard muted.isEmpty || stemsAllowed else { return withCapture(.stems) { [self] in setStems(muted, fade: fade) } }
        if !muted.isEmpty, !model.picking, model.shown { pickKey() }
        model.stemsFailed = false
        model.stemsMuted = muted
        if !muted.isEmpty { lastMutedStems = muted }
        pitch.stemsFade = fade ? 0.45 : 0.02
        pitch.mutedStems = muted
        engageStems(model.stemsAdjusted || (model.shown && model.stemsEngaged))
        log(muted.isEmpty ? "playing every stem" : "playing only \(Stem.shown.filter { !muted.contains($0) }.map(\.name).joined(separator: ", "))")
        syncKeptStems()
        refreshStatus()
        if pitchWanted, !pitch.running {
            startPitch()
        } else if !pitchWanted, !model.picking, follow == nil, pitch.running {
            pitch.stopSmoothly { [self] in logShift() }
        }
    }

    /// Starts or ends the separation, and the pitch change with it when nothing else needs it.
    private func engageStems(_ engaged: Bool) {
        guard engaged != model.stemsEngaged || engaged != pitch.stemsEngaged else { return }
        model.stemsEngaged = engaged
        pitch.stemsEngaged = engaged
        // Before the separation starts, which begins at the place that plays for the stems in Muskey Player.
        syncPlayerPitch()
        // Muskey Player has only the whole song's separation to play from, so one that failed gets another try.
        if engaged, stemsInPlayer, let path = filePlayer.current?.path { stemsCacheFailed.remove(path) }
        syncStemsCache()
        if !engaged {
            model.stemsProgress = nil
            model.karaokeCountdown = nil
            endKaraokeRestart()
            if fadeForPhone { fadeForPhone = false }
        }
        updateWatching(shown: model.shown)
        updateStemMeters(shown: model.shown)
        if pitchWanted, !pitch.running {
            // Stems that end never need the pitch change, which would ask for the permission over another app's song.
            if engaged { startPitch() }
        } else if !pitchWanted, !model.picking, follow == nil, pitch.running {
            pitch.stopSmoothly { [self] in logShift() }
        }
    }

    /// The stems from the cache, for the song that Muskey Player plays, once the whole song was separated: they play at
    /// the moment that plays, so a seek or karaoke's start over is instant. The whole song is separated in the
    /// background the first time that its stems are used, while the stems are separated as it plays.
    /// The stems that Muskey Player plays itself move with its song too.
    private var cachedStems: Bool { stemsInPlayer || (playsInFilePlayer && pitch.instantSeeks) }

    /// Muskey Player moved its song, for Muskey's seek or Control Center's scrubber, or Previous that starts it over.
    /// Now Playing reports some of these seconds later, so the stems from the cache learn of the move from the player,
    /// and wait for the new place when nobody asked them.
    private func playerMoved(to seconds: Double) {
        if Self.logKeys { log(String(format: "Muskey Player moved to %.2f s", seconds), .debug) }
        nowPlaying.moved(to: seconds, bundleID: FilePlayer.bundleID)
        stemsPlace.moved(to: seconds)
        guard playsInFilePlayer, let feed = pitch.stemsFeed else { return }
        feed.moved(to: seconds)
        // A move during the pause is known from here, before Now Playing reports it.
        if let song = pausedAt?.0 { pausedAt = (song, seconds) }
        if model.stemsEngaged, cachedStems, !feed.asked(seconds) {
            log(String(format: "Muskey Player moved the song to %.1f s", seconds))
            pitch.cachedSeek(to: seconds)
        }
    }

    private func syncStemsCache() {
        let path = playsInFilePlayer || stemsInPlayer ? filePlayer.current?.path : nil
        if path != stemsCacheLooked {
            stemsCacheLooked = path
            let cache = path.flatMap { StemsCache.open(for: $0) }
            if pitch.stemsFeed?.path != path || (pitch.stemsFeed == nil) != (cache == nil) || pitch.stemsFeed?.cache.url != cache?.url {
                pitch.stemsFeed = path.flatMap { path in cache.map { StemsFeed(cache: $0, path: path, speed: filePlayer.speed) } }
                if pitch.stemsFeed != nil { log("stems: the whole song is in the cache\(cache?.accurate == true ? ", separated accurately" : "")") }
            }
            syncAccurateStems()
        }
        if let feed = pitch.stemsFeed, let player = nowPlaying.player {
            feed.speed = filePlayer.speed
            feed.report(elapsed: player.elapsed, timestamp: player.timestamp, rate: player.rate)
        }
        // Another song stops the separation of the last one.
        if let building = stemsCache.path, building != path, building != notesStemsPath { stemsCache.cancel() }
        if let path, pitch.stemsFeed == nil, model.stemsEngaged, !stemsCacheFailed.contains(path) { stemsCache.start(path) }
        syncPlayerStems()
        syncSeekable()
    }

    // MARK: Region loop

    /// Moves the song back to the start of the loop for players other than Muskey Player, which loops by itself.
    private var loopTimer: Timer?
    /// The song that the loop belongs to: another song clears it.
    private var loopSong: [String?]?
    private var loopSnap: Task<Void, Never>?
    /// A time of the loop is typed in, so the keys over the HUD go to the field.
    private var loopTyping = false
    /// The tempo that the beat grid found around the start of the loop, for rounding its length when the song's
    /// tempo isn't known.
    private var loopGridBPM: Double?

    /// R starts the region loop where the song is, ends it, then clears it. With the lyrics showing, the loop takes
    /// whole lines: from the start of the line sung now to the end of the line sung at the second press. ⌥R sets an
    /// end exactly where it is pressed.
    /// `behind` is how much later than the Mac the press was heard, on a phone that plays the Mac's sound.
    private func pressLoop(snapping: Bool, behind: Double = 0) {
        guard let track = nowPlaying.track, track.title?.isEmpty == false, let duration = track.duration, duration > 0,
              let played = track.position(at: Date()) else { return log("region loop: the player gives no position for the song") }
        let now = max(0, played - behind)
        guard model.seekable else { return log("region loop: the song can't move at once now") }
        let lines = loopLines
        if let loop = model.loop, loop.end != nil {
            return clearLoop()
        } else if let loop = model.loop {
            var end = max(now, loop.start + 0.25)
            if let lines, let line = model.lyricLine, lines.indices.contains(line) {
                end = line + 1 < lines.count ? lines[line + 1].time : duration
                end = max(end, loop.start + 0.25)
            }
            model.loop?.end = end
            model.loop?.endPress = now
            log(String(format: "region loop ends at %.2f s", end))
            if snapping, lines == nil, let score = loopNotes { snapToNotes(.end, at: end, in: score) }
            else if snapping, lines == nil { snap(.end, at: end) } else { applyLoop() }
        } else {
            // A loop started on a paused song would end a quarter of a second later, at the next R.
            guard playGuess?.playing ?? track.playing else { return log("region loop: the song is paused, so R starts no loop") }
            var start = now
            if let lines, let line = model.lyricLine, lines.indices.contains(line) { start = lines[line].time }
            model.loop = LoopRegion(start: start, end: nil, startPress: now)
            loopSong = track.song
            log(String(format: "region loop starts at %.2f s", start))
            if snapping, lines == nil, let score = loopNotes { snapToNotes(.start, at: start, in: score) }
            else if snapping, lines == nil { snap(.start, at: start) }
        }
        forgetLoopPresses()
    }

    /// ⇧R loops the whole song with a region loop from its start to its end, and clears that loop. It takes the place of
    /// a region loop that is set.
    private func toggleSongLoop() {
        guard let track = nowPlaying.track, track.title?.isEmpty == false, let duration = track.duration, duration > 0 else {
            return log("region loop: the player gives no length for the song")
        }
        guard model.seekable else { return log("region loop: the song can't move at once now") }
        if model.loop?.coversSong(duration) == true { return clearLoop() }
        loopSnap?.cancel()
        withAnimation(.easeOut(duration: 0.2)) { model.loop = LoopRegion(start: 0, end: duration) }
        loopSong = track.song
        log(String(format: "region loop: the whole song, %.2f s", duration))
        applyLoop()
    }

    /// The notes of the song in the notes window, once they are done: R then snaps the ends of the loop to them instead of
    /// to the attacks in the audio.
    private var loopNotes: Score? {
        guard let notes = notesWindow.model, notes.done, notes.now() != nil else { return nil }
        return notes.fullScore
    }

    /// Moves an end of the loop to the notes: the start to the nearest note within half a beat, the end to the next note
    /// within a beat, or to the nearest sixteenth when no note is that close. Then the loop widens to cover any note that
    /// it would cut.
    private func snapToNotes(_ end: LoopEnd, at time: Double, in score: Score) {
        guard var loop = model.loop else { return }
        loopSnap?.cancel()
        let position = Score.position(of: time, in: score.beats)
        let onsets = score.onsets
        let sixteenth = (position * 4).rounded() / 4
        switch end {
        case .start:
            let onset = onsets.min { abs($0 - position) < abs($1 - position) }.flatMap { abs($0 - position) <= 0.5 ? $0 : nil } ?? sixteenth
            let start = score.encompassing(from: onset, to: onset).start
            loop.start = loop.end.map { min(score.time(at: start), $0 - 0.25) } ?? score.time(at: start)
        case .end:
            let from = Score.position(of: loop.start, in: score.beats)
            let onset = onsets.first { $0 >= position - 0.125 && $0 <= position + 1 && $0 > from } ?? max(sixteenth, from + 0.25)
            let widened = score.encompassing(from: from, to: onset)
            loop.start = score.time(at: widened.start)
            loop.end = max(score.time(at: widened.end), loop.start + 0.25)
        }
        log(String(format: "region loop: %@ snapped to the notes from %.2f s to %.2f s", end == .start ? "start" : "end",
                   time, end == .start ? loop.start : loop.end ?? 0))
        withAnimation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .spring(duration: 0.32, bounce: 0.35)) { model.loop = loop }
        applyLoop()
    }

    /// The timed lines of the lyrics, while they show in place of the key row or as karaoke.
    private var loopLines: [Lyrics.Line]? {
        guard model.lyricsShown, case let .found(lyrics) = model.lyrics, lyrics.timing != .estimated, !lyrics.lines.isEmpty else { return nil }
        return lyrics.lines
    }

    /// Moves an end of the loop to the attack or the beat next to where it was pressed, once the audio around the press
    /// is known: a file is read around it, and a song from another player needs the 0.15 seconds after the press first.
    private func snap(_ end: LoopEnd, at time: Double) {
        let path = playsInFilePlayer ? filePlayer.current?.path : nil
        let recorder = waveformRecorder
        let bpm = model.shownTempo?.bpm
        let startBPM = loopGridBPM
        let song = loopSong
        loopSnap?.cancel()
        loopSnap = Task { @MainActor [weak self] in
            var excerpt: (samples: [Float], start: Double)?
            if let path {
                let from = max(0, time - 8)
                excerpt = (await LoopSnap.excerpt(URL(fileURLWithPath: path), from: from, to: time + 1.5), from)
            } else {
                try? await Task.sleep(for: .milliseconds(300))
                excerpt = recorder?.excerpt(from: time - 10, to: time + 0.3)
            }
            guard let excerpt, !excerpt.samples.isEmpty, !Task.isCancelled else {
                self?.log("region loop: no audio around the press, the end stays where it was pressed")
                self?.applyLoop()
                return
            }
            let grid = await Task.detached(priority: .userInitiated) { LoopSnap.grid(excerpt.samples, start: excerpt.start) }.value
            guard let self, !Task.isCancelled, loopSong == song, var loop = model.loop else { return }
            if end == .start { loopGridBPM = grid.bpm }
            let snapped = end == .start ? LoopSnap.snap(time, grid: grid) : LoopSnap.snapEnd(time, start: loop.start, grid: grid, bpm: bpm, startBPM: startBPM)
            switch end {
            case .start: loop.start = loop.end.map { min(snapped, $0 - 0.25) } ?? snapped
            case .end: loop.end = max(snapped, loop.start + 0.25)
            }
            log(String(format: "region loop: %@ snapped from %.2f s to %.2f s (%d beats, %d attacks, %.0f BPM)", end == .start ? "start" : "end",
                       time, end == .start ? loop.start : loop.end ?? 0, grid.beats.count, grid.onsets.count, grid.bpm ?? 0))
            // The end slides to its snapped place with a small overshoot, which shows the snap without slowing anything.
            withAnimation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .spring(duration: 0.32, bounce: 0.35)) { self.model.loop = loop }
            applyLoop()
        }
    }

    /// The dashed lines at the presses fade a moment after each press.
    private func forgetLoopPresses() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
            guard let self, model.loop != nil else { return }
            withAnimation(.easeOut(duration: 0.4)) {
                self.model.loop?.startPress = nil
                self.model.loop?.endPress = nil
            }
        }
    }

    /// An end moved by its arrows, a drag or a typed time.
    private func setLoopEnd(_ end: LoopEnd, _ seconds: Double) {
        guard var loop = model.loop else { return }
        switch end {
        case .start: loop.start = max(0, seconds)
        case .end: loop.end = seconds
        }
        model.loop = loop
        model.wave.endMovedUnder = NSEvent.mouseLocation
        log(String(format: "region loop %@ set to %.2f s", end == .start ? "start" : "end", seconds))
        applyLoop()
    }

    /// ← or → over the tab of an end, which moves it as a click on its arrow does.
    private func nudgeLoopEnd(_ end: LoopEnd, by direction: Double, beat: Bool) {
        guard let loop = model.loop, let time = loop.time(of: end) else { return }
        let step = beat ? model.shownTempo.map { 60 / $0.bpm } ?? 0.5 : LoopRegion.nudge
        setLoopEnd(end, loop.clamped(end, time + direction * step, duration: nowPlaying.track?.duration ?? .infinity))
    }

    /// Repeats the part from the start to the end of the loop: Muskey Player at the exact end, other players with a
    /// seek once the song reaches the end, which lands within a few hundredths of a second.
    private func applyLoop() {
        loopTimer?.invalidate()
        loopTimer = nil
        guard let loop = model.loop, let end = loop.end else {
            if filePlayer.hasSong { filePlayer.loop(nil) }
            return
        }
        if playsInFilePlayer {
            filePlayer.loop((loop.start, end))
            // A song that already played past the end goes back at once.
            if let now = nowPlaying.track?.position(at: Date()), now > end || now < loop.start - 0.5 { seek(to: loop.start, flash: "repeat") }
            return
        }
        // The common modes keep it firing while the pointer drags an end of the loop.
        let timer = Timer(timeInterval: 0.02, repeats: true) { [weak self] _ in self?.checkLoopEnd() }
        RunLoop.main.add(timer, forMode: .common)
        loopTimer = timer
    }

    private func checkLoopEnd() {
        // A region that is recorded for a save plays through to its end, where the recording stops, and goes back after.
        // A paused song, or one more than a second from the end of the loop, is looked at four times a second instead of
        // fifty.
        let later = { [weak self] in self?.loopTimer?.fireDate = Date().addingTimeInterval(0.25) }
        guard songRecording == nil, let loop = model.loop, let end = loop.end, let track = nowPlaying.track, track.playing, model.seekable,
              let now = track.position(at: Date()) else { return later() ?? () }
        // A seek that the player hasn't reported yet.
        if let target = seekTarget, Date().timeIntervalSince(target.at) < 1 { return }
        // A loop of the whole song goes back a little before the end, before the player moves on to the next song.
        let lead = loop.coversSong(track.duration) ? 0.4 : 0.03
        guard now >= end - lead, now < end + 3 else {
            if now < end - lead - 1 || now >= end + 3 { later() }
            return
        }
        seekTarget = (track.song, loop.start, Date())
        moveSong(track, to: loop.start)
    }

    private func clearLoop() {
        guard model.loop != nil else { return }
        loopSnap?.cancel()
        withAnimation(.easeOut(duration: 0.15)) { model.loop = nil }
        model.wave.clearEnd()
        loopSong = nil
        applyLoop()
        log("region loop cleared")
    }

    /// Another song clears the loop of the last one.
    private func checkLoopSong() {
        guard model.loop != nil, let song = nowPlaying.track?.song, nowPlaying.track?.title?.isEmpty == false, song != loopSong else { return }
        if let loopSong, NowPlaying.Track.sameSong(song, loopSong) { return self.loopSong = song }
        log("region loop: the song changed from \(loopSong.map { $0.map { $0 ?? "–" }.joined(separator: " | ") } ?? "none") to \(song.map { $0 ?? "–" }.joined(separator: " | "))")
        clearLoop()
    }

    /// The keys over the HUD stay off while a loop time is typed, so digits and letters reach the field.
    private func loopTyping(_ typing: Bool) {
        loopTyping = typing
        if typing {
            panel.setInteraction(clickable: true, keyboard: true)
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKey()
        } else if !pointerOverWaveform, focusReturn != nil {
            giveFrontBack()
        }
        updateHoverKeys()
    }

    // MARK: Waveform

    /// Draws the waveform of a song from another player from what Muskey hears, while the HUD shows.
    private var waveformRecorder: WaveformRecorder?
    /// The cache key of the waveform that the HUD has, so the same song isn't read twice.
    private var waveformKey: String?
    private var waveformRead: Task<Void, Never>?
    /// Copies what the recorder drew into the HUD four times a second.
    private var waveformTimer: Timer?
    /// `--waveform-file FILE` prints the waveform that Muskey reads from a file, for testing.
    static let waveformTest = TestFlags.value("--waveform-file")

    /// The waveform of the song that plays: a file's is read whole, and another player's comes from the cache and
    /// from what Muskey hears while the HUD shows, until the whole song was heard.
    private func syncWaveform() {
        // A song from another app is heard while the HUD shows even with the waveform hidden, since T transcribes it
        // from what was heard.
        guard model.waveformShown || !playsInFilePlayer, let track = nowPlaying.track, track.title?.isEmpty == false, let duration = track.duration, duration > 0 else {
            stopWaveformRecorder()
            if !model.waveformShown || nowPlaying.track?.title?.isEmpty != false {
                waveformKey = nil
                if model.wave.waveform != nil { model.wave.waveform = nil }
            }
            return
        }
        if playsInFilePlayer, let path = filePlayer.current?.path {
            stopWaveformRecorder()
            guard let key = WaveformStore.key(file: path), key != waveformKey else { return }
            waveformKey = key
            model.wave.waveform = nil
            model.wave.lanes = false
            waveformRead?.cancel()
            waveformRead = Task { @MainActor [weak self] in
                var waveform = WaveformStore.load(key)
                if waveform == nil {
                    waveform = await WaveformReader.read(URL(fileURLWithPath: path))
                    if let waveform { WaveformStore.save(waveform, as: key) }
                }
                guard !Task.isCancelled, let self, waveformKey == key else { return }
                model.wave.waveform = waveform
                log(waveform == nil ? "waveform: the file can't be read" : "waveform: read the whole file", waveform == nil ? .error : .info)
                syncWaveformStems()
            }
            return
        }
        let key = WaveformStore.key(song: track.song, duration: duration)
        if key != waveformKey {
            stopWaveformRecorder()
            waveformRead?.cancel()
            waveformKey = key
            let waveform = WaveformStore.load(key) ?? SongWaveform(duration: duration)
            model.wave.waveform = waveform
            model.wave.lanes = false
            waveformRecorder = WaveformRecorder(song: track.song, key: key, waveform: waveform)
        }
        guard let recorder = waveformRecorder else { return }
        if let player = nowPlaying.player { recorder.report(player) }
        // A hidden HUD shows no waveform. A song heard whole is still heard while the HUD shows, for the ends of the
        // region loop, which snap to the audio around them. A song that plays to its end for its notes is heard with
        // the HUD hidden too.
        let wanted = model.shown || liveCapture?.recorder === recorder
        // Without System Audio Recording, another app's song shows only the waveform drawn before.
        if wanted, !recorder.running, AudioCapturePermission.granted {
            do {
                try recorder.start(SystemAudioTap())
                log("waveform: drawing the song while it plays")
            } catch {
                log("waveform: the tap failed: \(error)", .error)
            }
            waveformTimer?.invalidate()
            waveformTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.publishRecordedWaveform() }
        } else if !wanted, recorder.running {
            stopWaveformRecorder(keep: true)
        }
    }

    private func publishRecordedWaveform() {
        guard let recorder = waveformRecorder, recorder.key == waveformKey else { return }
        let (waveform, changed) = recorder.take()
        if changed, model.waveformShown { model.wave.waveform = waveform }
        // The picker of T shows how much of a song from another app was heard, which grows while it plays.
        if model.notesPicking?.heard != nil {
            let heard = recorder.capturedSeconds
            if abs((model.notesPicking?.heard ?? 0) - heard) >= 1 { model.notesPicking?.heard = heard }
        }
    }

    /// Stops drawing from what Muskey hears and keeps what was drawn on disk. `keep` leaves the recorder for the same
    /// song, which goes on drawing once the HUD shows again.
    private func stopWaveformRecorder(keep: Bool = false) {
        waveformTimer?.invalidate()
        waveformTimer = nil
        guard let recorder = waveformRecorder else { return }
        recorder.stop()
        let (waveform, _) = recorder.take()
        if waveform.heard > 0 { WaveformStore.save(waveform, as: recorder.key) }
        if !keep { waveformRecorder = nil }
    }

    /// The lanes of the stems, from the stems of the whole song once they are in the cache.
    private func syncWaveformStems() {
        guard playsInFilePlayer, let path = filePlayer.current?.path, let key = waveformKey, let waveform = model.wave.waveform, waveform.stems == nil,
              let cache = StemsCache.open(for: path) else { return }
        let base = waveform
        Task { @MainActor [weak self] in
            let stems = await Task.detached(priority: .utility) { WaveformReader.stems(cache) }.value
            guard let self, waveformKey == key else { return }
            var waveform = model.wave.waveform ?? base
            waveform.stems = stems
            // In one animation with the glass, which grows with the lanes that this brings.
            withAnimation(Self.glassResize) { self.model.wave.waveform = waveform }
            WaveformStore.save(waveform, as: key)
            log("waveform: lanes for the stems")
        }
    }

    /// W shows or hides the waveform, and remembers it.
    private func toggleWaveform() {
        withAnimation(Self.glassResize) { prefs.waveform.toggle() }
        log("waveform \(prefs.waveform ? "on" : "off")")
    }

    /// Holding W shows the waveform again after the press hid it, and turns the lanes of the stems on or off, or only on
    /// when the waveform was hidden before the press.
    private func holdWaveform(shown: Bool) {
        if !prefs.waveform { toggleWaveform() }
        if !shown, model.wave.lanes { return }
        toggleWaveformLanes()
    }

    /// A change that makes the glass taller or shorter, done in one animation with the glass. The views that animate it
    /// on their own leave the glass to jump to its new size while they move, which shook the HUD.
    static let glassResize = Animation.snappy(duration: 0.25)

    /// ⌥W: one lane per stem, or the whole song again. A song without stems is separated first: a song in Muskey
    /// Player quietly as a whole, with the lanes once it is done, and a song from another app as it plays, with
    /// lanes that fill in from what its stems play.
    private func toggleWaveformLanes() {
        guard model.waveformStyle == .ribbon else { return log("waveform: lanes only in the ribbon style") }
        if lanesAvailable || model.wave.lanes {
            withAnimation(Self.glassResize) { model.wave.lanes.toggle() }
            if !model.wave.lanes { stopLanesSeparation() }
            return log("waveform: lanes \(model.wave.lanes ? "on" : "off")")
        }
        guard model.stemsAvailable, model.track?.title?.isEmpty == false else {
            return log("waveform: no lanes without the common instruments model")
        }
        model.wave.lanes = true
        if playsInFilePlayer, let path = filePlayer.current?.path {
            if StemsCache.open(for: path) != nil { return syncWaveformStems() }
            if stemsCacheFailed.contains(path) {
                model.wave.lanes = false
                return log("waveform: no lanes, the separation of this song failed")
            }
            if stemsCache.path != path { stemsCache.start(path) }
            log("waveform: separating the whole song for the lanes")
            watchLanesSeparation(path)
        } else {
            log("waveform: separating the stems for the lanes")
            if !model.stemsEngaged { separate() }
        }
    }

    /// Shows how much of the song is separated while ⌥W waits for its stems, until the lanes show, the song changes or
    /// ⌥W turns them off.
    private var lanesTimer: Timer?
    private func watchLanesSeparation(_ path: String) {
        lanesTimer?.invalidate()
        model.wave.lanesSeparating = stemsCache.path == path ? stemsCache.fraction : 0
        lanesTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickLanesSeparation(path) }
        }
    }

    private func tickLanesSeparation(_ path: String) {
        guard model.wave.lanes, model.wave.waveform?.stems == nil, filePlayer.current?.path == path else { return stopLanesSeparation() }
        if stemsCacheFailed.contains(path) {
            model.wave.lanes = false
            log("waveform: no lanes, the separation of this song failed")
            return stopLanesSeparation()
        }
        let fraction = stemsCache.path == path ? stemsCache.fraction : 0
        if model.wave.lanesSeparating != fraction { model.wave.lanesSeparating = fraction }
    }

    private func stopLanesSeparation() {
        lanesTimer?.invalidate()
        lanesTimer = nil
        if model.wave.lanesSeparating != nil { model.wave.lanesSeparating = nil }
    }

    /// One waveform per instrument can show: from the stems of the whole song of Muskey Player, or from what the stems
    /// of a song from another app play, which fill in while it plays.
    private var lanesAvailable: Bool {
        model.wave.waveform?.stems != nil || (liveRecorder != nil && model.stemsEngaged && !cachedStems)
    }

    /// The waveform of the HUD can zoom: it shows as a ribbon, with the song's waveform read.
    private var waveformPinchable: Bool { model.waveformShown && model.waveformStyle == .ribbon && model.wave.waveform != nil }

    /// Zooms the waveform by `factor`, from the whole song to a close-up of a few seconds. A factor of 0 shows the
    /// whole song.
    private func zoomWaveform(_ factor: Double) {
        guard waveformPinchable else { return }
        let before = model.wave.zoom
        withAnimation(.snappy(duration: 0.2)) { model.wave.zoom(by: factor) }
        if Self.logKeys, before != model.wave.zoom { log(String(format: "waveform zoom %.1f", model.wave.zoom), .debug) }
    }

    /// The pointer of `event` is over the list of the queue, while it shows.
    private func overQueue(_ event: NSEvent) -> Bool {
        guard model.backShown, let frame = model.queueFrame, let view = panel.contentView else { return false }
        let local = view.convert(event.locationInWindow, from: nil)
        return frame.contains(CGPoint(x: local.x, y: view.isFlipped ? local.y : view.bounds.height - local.y))
    }

    /// The pointer of `event` is over the waveform.
    private func overWaveform(_ event: NSEvent) -> Bool {
        overWaveform(inWindow: event.locationInWindow)
    }

    /// A point on the screen is over the waveform of the HUD, or `above` points above it, where the tabs of the region
    /// loop stand.
    private func overWaveform(screen point: NSPoint, above: CGFloat = 0) -> Bool {
        guard panel.isVisible, panel.frame.contains(point) else { return false }
        return overWaveform(inWindow: panel.convertPoint(fromScreen: point), above: above)
    }

    private func overWaveform(inWindow point: NSPoint, above: CGFloat = 0) -> Bool {
        guard let view = panel.contentView else { return false }
        let local = view.convert(point, from: nil)
        let point = CGPoint(x: local.x, y: view.isFlipped ? local.y : view.bounds.height - local.y)
        return model.scroll.frames.values.contains {
            $0.region == .waveform && CGRect(x: $0.frame.minX, y: $0.frame.minY - above, width: $0.frame.width, height: $0.frame.height + above).contains(point)
        }
    }

    /// A pinch with the pointer over the waveform zooms it. Returns true when the waveform zoomed.
    private func pinch(_ event: NSEvent) -> Bool {
        let over = model.shown && overWaveform(screen: NSEvent.mouseLocation)
        if event.phase == .began { log("pinch began " + (over ? "over the waveform" : "away from the waveform"), .debug) }
        guard over else { return false }
        zoomWaveform(1 + Double(event.magnification))
        return true
    }

    /// The Separate instruments and vocals button: separates the song with every stem playing, and shows the stems in
    /// place of the button. Like the keys, it pins the HUD open.
    private func separate() {
        guard model.stemsAvailable, !model.stemsEngaged else { return }
        // The stems of another app's song play through the pitch change, which hears the system's audio.
        guard stemsAllowed else { return withCapture(.stems) { [self] in separate() } }
        if !model.picking, model.shown { pickKey() }
        model.stemsFailed = false
        lastMutedStems = model.stemsMuted
        engageStems(true)
        log("separating, with every stem playing")
        refreshStatus()
    }

    private func retryStems() {
        model.stemsFailed = false
        if lastMutedStems.isEmpty { separate() } else { setStems(lastMutedStems) }
    }

    /// The model couldn't load or run. Every stem plays again, and the pill on the stems row offers Retry.
    private func stemsFailed(_ reason: String) {
        log("stems failed: \(reason)", .error)
        model.stemsMuted = []
        model.stemVolumes = [:]
        pitch.stemVolumes = [:]
        model.stemsFailed = true
        engageStems(false)
        refreshStatus()
    }

    private var stemModelRelease: DispatchWorkItem?

    /// The model warms up once the pointer is on the HUD or the picker opens, so a chip pressed a moment later doesn't
    /// wait 3 seconds for Core ML. A HUD that only shows a key loads nothing.
    private func warmUpStems() {
        // A song whose stems are all in the cache plays them from there, so the model stays out of memory.
        guard model.stemsAvailable, pitch.stemsFeed == nil, model.hovering || model.picking else { return }
        StemModel.warmUp()
    }

    /// Fifteen minutes after the HUD closed with every stem playing, the model is freed. Each load makes Core ML
    /// compile the model for the GPU again and write hundreds of megabytes to disk, so a HUD that opens every few
    /// minutes keeps it.
    private func prepareStemModel(shown: Bool) {
        stemModelRelease?.cancel()
        stemModelRelease = nil
        if shown {
            model.stemsAvailable = StemModel.installed
        } else if !model.stemsAdjusted {
            let release = DispatchWorkItem { [weak self] in
                guard let self, !model.shown, !model.stemsAdjusted else { return }
                StemModel.unload()
            }
            stemModelRelease = release
            DispatchQueue.main.asyncAfter(deadline: .now() + 900, execute: release)
        }
    }

    private var stemMeterClock: Timer?
    /// `--log-stems` logs the stems' delay and counters four times a second while they play.
    private static let logStems = TestFlags.has("--log-stems")
    private var stemsLoggedAt = Date.distantPast

    private var arrivalClear: DispatchWorkItem?

    /// The stems and the lyrics delay play the song seconds behind it, so a new song is heard that much later than the
    /// player starts it. Its record waits in a loading state until then, while the last song plays out.
    private func songArrives() {
        arrivalClear?.cancel()
        let behind = pitch.stemsOn || lyricsDelayed ? pitch.stemsDelay : 0
        guard behind > 0.5 else {
            if model.songArriving != nil { model.songArriving = nil }
            return
        }
        let now = Date()
        model.songArriving = now ... now.addingTimeInterval(behind)
        log(String(format: "the new song is heard in %.1f s, its record waits until then", behind))
        let clear = DispatchWorkItem { [weak self] in self?.model.songArriving = nil }
        arrivalClear = clear
        DispatchQueue.main.asyncAfter(deadline: .now() + behind, execute: clear)
    }

    /// The backspins that the output played so far, from the shifter that plays now.
    private var spinsSeen: UInt32 = 0

    /// The records turn back with each new backspin of the output, while the HUD shows them.
    private func checkSpins() {
        let spins = pitch.spins
        guard spins != spinsSeen else { return }
        // A new shifter counts from 0 again.
        if spins > spinsSeen {
            log("the output stepped back in the song" + (fadeToStart ? ", with a fade to the start" : pitch.fadeSteps ? ", with a fade" : ", with a backspin"))
            model.seekWait = nil
            recordRewound()
            if fadeToStart { fadeToStart = false }
        }
        spinsSeen = spins
    }

    /// Reads the level of each stem 20 times a second, and what the stems wait for, while the HUD or the phone's song
    /// view shows them.
    private func updateStemMeters(shown: Bool) {
        let wanted = (shown || phoneShowsSong) && model.stemsEngaged
        if !wanted {
            stemMeterClock?.invalidate()
            stemMeterClock = nil
            if model.stemsProgress != nil { model.stemsProgress = nil }
            if model.karaokeCountdown != nil { model.karaokeCountdown = nil }
            if model.stemMeters.levels.contains(where: { $0 != 0 }) { model.stemMeters.levels = Array(repeating: 0, count: Stem.allCases.count) }
            return
        }
        guard stemMeterClock == nil else { return }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let self else { return }
            notePosition(nowPlaying.track)
            // The phone's song view closed while the HUD is hidden.
            if !model.shown, !phoneShowsSong { return updateStemMeters(shown: false) }
            // Stems from the cache take over in a moment, with nothing to wait for.
            var progress = stemsInPlayer ? playerStemsProgress() : cachedStems ? nil : pitch.stemsWaited.map { waited -> StemsProgress in
                StemModel.prepared ? .separating(min(0.97, waited / Self.stemsWait)) : .loading
            }
            // A paused song sends no sound to separate as it plays, but Muskey Player's whole song is separated in the
            // background all the same, and its stems play from the cache once it is done.
            if case .separating = progress, !stemsInPlayer, !model.playing, playsInFilePlayer, let building = stemsCache.path,
               building == filePlayer.current?.path {
                progress = .separating(min(0.99, max(0.01, stemsCache.fraction)))
            }
            // A cache that stopped lining up with the song takes the seek keys away again.
            syncSeekable()
            if model.stemsProgress != progress { model.stemsProgress = progress }
            if karaokeRestart == .waitingForModel {
                if stemsInPlayer { restartInPlayer() } else if StemModel.prepared { beginKaraokeRestart() }
            }
            let countdown = karaokeCountdown(progress)
            if model.karaokeCountdown != countdown { model.karaokeCountdown = countdown }
            let levels = stemsInPlayer ? playerStemLevels() : Stem.allCases.map { self.pitch.stemLevel($0) }
            if model.stemMeters.levels != levels { model.stemMeters.levels = levels }
            // A song from another app gets one waveform per instrument from what its stems play, as its waveform is
            // drawn from what Muskey hears.
            let delay = pitch.stemsDelay
            if Self.logStems, let counters = pitch.stemsCounters, Date().timeIntervalSince(stemsLoggedAt) >= 0.25 {
                stemsLoggedAt = Date()
                log(String(format: "stems: delay %.2f, captured %llu, played %llu, cached %d, position %.2f, HUD's song %.2f, seek target %.2f", delay,
                           counters.captured, counters.played, pitch.stemsCached ? 1 : 0, nowPlaying.track?.position(at: Date()) ?? -1,
                           model.track?.position(at: Date()) ?? -1, seekTarget.map { $0.seconds + Date().timeIntervalSince($0.at) } ?? -1), .debug)
            }
            if progress == nil, !cachedStems, delay > 0, let recorder = liveRecorder, recorder.running {
                recorder.addStems(levels, delay: delay)
            }
            checkSpins()
        }
        RunLoop.main.add(timer, forMode: .common)
        stemMeterClock = timer
    }

    private func setLayout(card: Bool) {
        model.shortcuts = false
        model.card = card
        UserDefaults.standard.set(card ? "card" : "wide", forKey: "layout")
        log("layout \(card ? "card" : "wide")")
    }

    /// Another song started while a key is kept: a listen finds its key and moves it to the kept one. Another song
    /// that starts while the key picker is open gets a listen too, so the HUD shows its key and not the last song's.
    /// Without a kept key, the pitch change runs on at the same shift, and the keys relabel once the new key is known.
    private func songChanged(_ track: NowPlaying.Track) {
        // A recording from the microphone keeps the HUD: a song that another player or a phone starts meanwhile gets
        // no listen, which would take the HUD's place and close it on its silence.
        if micRecorder != nil { return log("song changed while the microphone records, no listen", .debug) }
        // The iPhone app moves the songs that it opens to its own kept key.
        let target = keptSkipped && nowPlaying.player?.bundleID == FilePlayer.bundleID ? nil : keptKey
        // A HUD that shows gets the new song's key, so it never shows the last song's key over the new song.
        guard target != nil || (model.shown && model.saving == nil && model.phase != .idle) else { return }
        // The song that the HUD already listens to or shows, as when a player reports the song that it just started.
        if target == nil, state != .idle, listenSong == track.song { return }
        redetecting = false
        if !model.shown { stayOpen = false }
        log(target.map { "song changed, moving it to \($0.name)" } ?? "song changed, listening for its key", .notice)
        // A song in Muskey Player has its key read from its file. Another app's song needs System Audio Recording, which
        // a song change never asks for: only a person using a feature that hears other apps does.
        guard AudioCapturePermission.granted || listenFile != nil || fileStarting else {
            return log("no listen without system audio recording", .notice)
        }
        stopCapture()
        analyzer = nil
        session += 1
        state = .listening
        follow = target
        followByPerson = false
        followApplied = false
        model.moved = nil
        model.pending = target
        songChangedAt = Date()
        // The shift of the last song means nothing for this one, so it plays in its own key until the first estimate.
        // The pitch change keeps running at 0, so moving it doesn't start the tap over.
        if target != nil, model.shift != 0 {
            setShift(0, relative: false, byPerson: false)
            log("original key until the new song's key is found")
        }
        listen()
    }

    /// Moves the new song to the kept key on the first estimate, and once more on the final estimate of the listen if
    /// that one needs another shift. A final estimate that only swaps the key for its relative keeps the shift and
    /// renames the keys.
    private func retarget(_ key: DetectedKey, to target: DetectedKey, final: Bool, byPerson: Bool = false) {
        let shift = key.shift(to: target)
        let relative = target.minor != key.minor
        if shift == model.shift, followApplied {
            model.relative = relative
            return refreshStatus()
        }
        followApplied = true
        setShift(shift, relative: relative, byPerson: false)
        if byPerson { return log("kept \(model.heard?.name ?? target.name) after the key turned out to be \(key.name), \(Shift.text(shift))") }
        model.pending = nil
        model.moved = KeyMove(from: key, to: model.heard ?? target)
        log("moved \(key.name) to \(model.heard?.name ?? target.name), \(Shift.text(shift))")
    }

    /// A song change listen that heard nothing keeps the shift that the song plays at.
    private func followFailed(_ reason: String) {
        log(reason, .notice)
        model.pending = nil
        state = .showing
        if model.picking {
            model.phase = .done
        } else {
            dismiss()
        }
    }

    private var hoverKeys: [HoverKey: HotKey] = [:]
    /// What each key over the HUD does, also when its hotkey couldn't be registered, for the HUD in the library, which
    /// gets some of them as its own key events.
    private var hoverActions: [HoverKey: () -> Void] = [:]
    /// ⌘, opens Settings while the pointer is over the HUD, in every state of the HUD, so it lives apart from the
    /// hover keys that come and go with the phase, the picker and the lyrics editor.
    private var settingsKey: HotKey?
    private var optionWatch: Timer?

    private let lyricsFinder = LyricsFinder()
    /// The made-up song of `--lyrics-test` keeps its lyrics apart from the real ones, so one test doesn't reuse the
    /// lyrics that Whisper wrote for another song in an earlier test.
    private let lyricsStore = lyricsTest == nil ? LyricsStore.main : LyricsStore(url: URL(fileURLWithPath: "/tmp/muskey-lyrics-test.json"))
    private lazy var lyricsSync = LyricsSync(store: lyricsStore)
    private var lyricsEditor: LyricsEditorWindowController?
    /// The song that the lyrics in the HUD belong to.
    private var lyricsSong: String?
    private var lyricsClock: Timer?

    /// The L key and the lyrics button: the lyrics in place of the key, or the key again. A HUD that opens starts
    /// on the key.
    private func toggleLyrics() {
        if !model.picking { pickKey() }
        guard model.picking else { return }
        model.shortcuts = false
        model.lyricsShown.toggle()
        if !model.lyricsShown { model.lyricsFocus = false }
        log(model.lyricsShown ? "lyrics shown" : "lyrics hidden")
        if model.lyricsShown {
            loadLyrics()
        } else {
            lyricsSong = nil
            lyricsSync.end()
        }
        updateLyricsClock(shown: model.shown)
        updateHoverKeys()
    }

    /// Lyrics added by hand for the song on the record, or the lyrics services', asked for once per song while the
    /// lyrics show.
    private func loadLyrics(again: Bool = false) {
        guard model.lyricsShown, model.shown else { return }
        guard let track = model.track, let song = LyricsFinder.id(track) else {
            lyricsSong = nil
            lyricsSync.end()
            if model.lyrics != .none { model.lyrics = .none }
            return
        }
        guard again || song != lyricsSong else { return }
        lyricsSong = song
        lyricsSync.end()
        model.lyricLine = nil
        if let text = lyricsStore.text(for: song) {
            let lyrics = Lyrics.parse(lrc: text) ?? Lyrics.estimate(plain: text, duration: track.duration ?? 200)
            return showLyrics(lyrics.map { .found($0) } ?? .notFound, song: song, track: track)
        }
        if let known = lyricsFinder.known(track) { return showLyrics(known, song: song, track: track) }
        model.lyrics = .loading
        lyricsFinder.find(track) { [weak self] state in
            guard let self, lyricsSong == song else { return }
            showLyrics(state, song: song, track: track)
            log("lyrics: \(Self.describe(state))")
        }
    }

    private let network = NWPathMonitor()
    private var online = true

    /// Lyrics that failed because the Mac was offline are looked up again once it is back online, without Retry.
    private func networkChanged(online: Bool) {
        defer { self.online = online }
        guard online, !self.online, model.lyricsShown, model.lyrics == .failed else { return }
        log("lyrics: back online, looking them up again")
        retryLyrics()
    }

    /// `--lyrics-plain` drops the times of synced lyrics, to test the timing by listening on any song, and logs how
    /// far the heard times are from the dropped ones. With `--pick`, the lyrics show from the start.
    private static let lyricsPlain = TestFlags.has("--lyrics-plain")
    private var droppedTimes: [Double]?

    private func showLyrics(_ state: LyricsState, song: String, track: NowPlaying.Track) {
        var state = state
        droppedTimes = nil
        if Self.lyricsPlain, case let .found(lyrics) = state, lyrics.timing == .synced,
           let plain = Lyrics.estimate(plain: lyrics.lines.map(\.text).joined(separator: "\n"), duration: track.duration ?? 200)
        {
            // The estimate drops breaks in a row, so each of its lines takes the time of the next line with its text.
            var next = 0
            droppedTimes = plain.lines.map { line in
                guard let index = lyrics.lines[next...].firstIndex(where: { $0.text == line.text }) else { return -1 }
                next = index + 1
                return lyrics.lines[index].time
            }
            droppedLogged = 0
            state = .found(plain)
        }
        lyricsFit?.cancel()
        lyricsFit = nil
        lyricsFitBusy = false
        lyricsMoved = false
        lyricsFixManual = false
        lyricsOriginal = nil
        model.lyricsTiming = nil
        model.lyricsShift = 0
        model.lyricsTimingKept = false
        let file = lyricsFile, player = lyricsPlayer(track), path = file == nil ? nil : filePlayer.current?.path
        lyricsApp = player
        if case let .found(lyrics) = state, lyrics.timing == .synced, !lyrics.lines.isEmpty, let source = file ?? player {
            // Lyrics with times show moved by the shift that the Fix timing pill left for this file, or for this song
            // in the app that plays it, and the pill shows what a fit found: the offset to apply, or the times right.
            lyricsOriginal = lyrics
            let key = LyricsFit.key(lyrics)
            let shift = lyricsStore.shift(for: song, key: key, file: source)
            if shift != 0 {
                state = .found(lyrics.moved(by: shift))
                lyricsMoved = true
                model.lyricsShift = shift
                model.lyricsTimingKept = true
                log(String(format: "lyrics: their times moved by %+.2f s, kept from an earlier play", shift))
            }
            if file != nil { readLyricsTiming(of: lyrics, song: song) }
            if let kept = lyricsStore.fit(for: song, key: key, file: source) {
                model.lyricsTimingKept = true
                // A fit kept before the limit for an offset went up reads as right below it.
                model.lyricsTiming = switch kept.offset {
                case let offset? where abs(offset) >= LyricsFit.smallestOffset: .found(offset)
                case .some: .onTime
                case nil: .unknown
                }
            } else if lyricsFitCanRun {
                model.lyricsTiming = .unchecked
                if prefs.timingConditions.hold { fitLyrics(lyrics, song: song, duration: track.duration) }
            } else {
                model.lyricsTiming = .idle
                // A song from another app is checked against its vocals while it plays, once, as Settings allows. The
                // pill stays idle until the check has an answer, since a click has nothing to start here.
                if file == nil, let player { lyricsSync.check(song: song, lyrics: lyrics, player: player, duration: track.duration) }
            }
        }
        if case let .found(lyrics) = state, lyrics.timing == .estimated {
            lyricsSync.begin(song: song, lyrics: lyrics, file: file, path: path, player: player, duration: track.duration)
            if !lyricsSync.fitted, prefs.timingConditions.hold { fitLyrics(lyrics, song: song, duration: track.duration) }
        }
        // A song that LRCLIB doesn't have: the lyrics that Whisper wrote in an earlier play, or Whisper writes them now.
        var writing = false
        if state == .notFound {
            let earlier = lyricsStore.written(for: song).flatMap { Lyrics.parse(lrc: $0) }?.lines ?? []
            let covered = lyricsStore.covered(for: song)
            if LyricsCoverage.complete(covered, duration: track.duration) {
                log("lyrics: \(earlier.count) lines written earlier, the whole song was transcribed")
            } else if lyricsSync.transcribe(song: song, path: path, written: earlier, covered: covered, duration: track.duration) {
                writing = true
                log(earlier.isEmpty && covered.isEmpty ? "lyrics: writing them by ear"
                    : "lyrics: \(earlier.count) lines written earlier over \(Int(covered.reduce(0) { $0 + $1.upperBound - $1.lowerBound })) seconds, writing the rest by ear")
            }
            if writing || !earlier.isEmpty { state = .found(Lyrics(lines: earlier, timing: .written)) }
        }
        if model.lyricsWriting != writing { model.lyricsWriting = writing }
        model.lyrics = state
        lyricsTimingChanged()
        updateLyricLine()
    }

    /// The fit of the lyrics onto the vocals that is being worked out.
    private var lyricsFit: Task<Void, Never>?
    /// The fit runs off the main thread and can't be stopped halfway, so another one doesn't start meanwhile.
    private var lyricsFitBusy = false
    /// Counts the fits started, so that a fit that ends clears only its own task.
    private var lyricsFitGeneration = 0
    /// The lyrics that show were moved by the offset that a fit found.
    private var lyricsMoved = false
    /// Lyrics with times at their own times, which the Fix timing pill moves and puts back.
    private var lyricsOriginal: Lyrics?
    /// The shifts on their way into the tags of files, by the file's path.
    private var lyricsTimingWrites: [String: Task<Void, Never>] = [:]
    /// The Fix timing pill was clicked: the fit shows its progress, and the offset it finds moves the lines at once.
    /// A check that started by itself only turns the pill red.
    private var lyricsFixManual = false
    /// The app that plays the song whose lyrics show, as the fits of its songs are kept. Nil for Muskey Player.
    private var lyricsApp: String?
    /// A fit can run for the song: both models are installed and the song plays in Muskey Player.
    private var lyricsFitCanRun: Bool { AlignerModel.installed && StemModel.installed && lyricsFile != nil }
    /// The file that Muskey Player plays, as the name of its stems in the cache. A fit of the lyrics belongs to that
    /// file: the same song in another file or from another player can start seconds earlier or later.
    private var lyricsFile: String? {
        guard playsInFilePlayer, let path = filePlayer.current?.path else { return nil }
        return StemsCache.url(for: path)?.lastPathComponent
    }

    /// The app that plays the song, when it isn't Muskey Player. What a fit finds for a song from another app is kept
    /// for that app: its audio comes as the song plays, and the same song in another app can start a moment earlier
    /// or later.
    private func lyricsPlayer(_ track: NowPlaying.Track) -> String? {
        guard !playsInFilePlayer, let bundle = track.bundleID, bundle != FilePlayer.bundleID else { return nil }
        return "app." + bundle
    }

    /// The stems of the whole song came into the cache while its lyrics show: lyrics with times that nothing checked
    /// yet are checked for an offset now.
    private func fitShownLyrics() {
        guard model.lyricsShown, !lyricsFitBusy, model.lyricsTiming == .unchecked, prefs.timingConditions.hold, let song = lyricsSong, let track = model.track,
              LyricsFinder.id(track) == song, let lyrics = lyricsOriginal else { return }
        fitLyrics(lyrics, song: song, duration: track.duration)
    }

    /// A click on the Fix timing pill: puts shifted lines back at their own times, checks the lyrics when nothing is
    /// known, and applies an offset that was found.
    private func pressLyricsTiming() {
        if model.lyricsShift != 0, model.lyricsTiming != .failed {
            if case .working? = model.lyricsTiming { return }
            return setLyricsShift(0)
        }
        switch model.lyricsTiming {
        case .unchecked?, .failed?:
            guard lyricsFitCanRun, let song = lyricsSong, let track = model.track, let lyrics = lyricsOriginal, let path = filePlayer.current?.path else { return }
            lyricsFixManual = true
            log("lyrics: Fix timing pressed")
            model.lyricsTiming = .working(StemsCache.open(for: path) == nil ? stemsCache.fraction : nil)
            // A check that started by itself goes on, and shows its progress from now on.
            if lyricsFit == nil { fitLyrics(lyrics, song: song, duration: track.duration) }
        case let .found(offset)?:
            setLyricsShift(offset)
        default:
            break
        }
    }

    /// Shows lyrics with times moved by `seconds`, 0 for their own times, and keeps that for the next play of the
    /// song in the same file or app.
    private func setLyricsShift(_ seconds: Double) {
        guard let timing = showLyricsShift(seconds) else { return }
        writeLyricsTiming(timing)
    }

    /// Shows the lines moved and keeps the shift in the store, as set at `at`. Gives what the file's tags keep of it.
    @discardableResult
    private func showLyricsShift(_ seconds: Double, at: Double = Date().timeIntervalSince1970) -> LyricsTiming? {
        guard let song = lyricsSong, let original = lyricsOriginal, let source = lyricsFile ?? lyricsApp, case let .found(shown) = model.lyrics,
              shown.timing == .synced else { return nil }
        // Hundredths keep the arrows from adding up to 0.49999 and showing -0.0.
        let seconds = min(max((seconds * 100).rounded() / 100, -60), 60)
        model.lyrics = .found(seconds == 0 ? original : original.moved(by: seconds))
        lyricsMoved = seconds != 0
        model.lyricsShift = seconds
        let timing = LyricsTiming(shift: seconds, mark: Self.timingMark(original), at: at)
        lyricsStore.setShift(seconds, for: song, key: LyricsFit.key(original), file: source, at: timing.at)
        model.lyricsTimingKept = seconds != 0 || lyricsStore.fit(for: song, key: LyricsFit.key(original), file: source) != nil
        updateLyricLine()
        log(seconds == 0 ? "lyrics: back at their own times" : String(format: "lyrics: their times moved by %+.2f s", seconds))
        return timing
    }

    private static func timingMark(_ lyrics: Lyrics) -> String { LyricsTiming.mark(of: lyrics.lines.map { ($0.time, $0.text) }) }

    /// Writes the shift into the tags of the song's file, for the iPhones, iPads and Apple TVs that play it, once the
    /// arrows rest. Only for songs of the music folders, the ones that other devices get.
    private func writeLyricsTiming(_ timing: LyricsTiming) {
        guard playsInFilePlayer, let path = filePlayer.current.map({ realPath($0.path) }),
              prefs.remoteFolders.contains(where: { path.hasPrefix(realPath($0) + "/") }) else { return }
        lyricsTimingWrites[path]?.cancel()
        lyricsTimingWrites[path] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.lyricsTimingWrites[path] = nil
            if await !TagEdit.keep(timing, in: URL(fileURLWithPath: path)) { self?.log("lyrics: the shift can't be kept in the file's tags") }
        }
    }

    /// Reads the shift from the tags of the song's file, which another device may have set.
    private func readLyricsTiming(of lyrics: Lyrics, song: String) {
        guard let path = filePlayer.current?.path else { return }
        Task { @MainActor [weak self] in
            let items = (try? await AVURLAsset(url: URL(fileURLWithPath: path)).load(.metadata)) ?? []
            let timing = LyricsTiming(text: await TagEdit.lyricsTiming(items))
            guard let self, lyricsSong == song, lyricsOriginal == lyrics else { return }
            if let timing { return takeLyricsTiming(timing) }
            // A shift that was set before the tags kept it, or whose write was cut off.
            if model.lyricsShift != 0 { writeLyricsTiming(LyricsTiming(shift: model.lyricsShift, mark: Self.timingMark(lyrics))) }
        }
    }

    /// Shows the lines moved by the shift of the file's tags, when it belongs to these lyrics and is newer than the one
    /// kept here.
    private func takeLyricsTiming(_ timing: LyricsTiming) {
        guard let song = lyricsSong, let original = lyricsOriginal, let source = lyricsFile, timing.fits(Self.timingMark(original)),
              timing.at > lyricsStore.shiftTime(for: song, key: LyricsFit.key(original), file: source), timing.shift != model.lyricsShift
        else { return }
        showLyricsShift(timing.shift, at: timing.at)
    }

    /// The tags of the song that plays were edited, maybe by an iPhone that moved the lines of its lyrics.
    private func lyricsTimingEdited(_ done: [TagEdit.Done]) {
        guard playsInFilePlayer, let path = filePlayer.current.map({ realPath($0.path) }) else { return }
        for change in done where change.before.lyricsTiming != change.after.lyricsTiming && TagEdit.samePath(change.to.path, path) {
            if let timing = LyricsTiming(text: change.after.lyricsTiming) { takeLyricsTiming(timing) }
        }
    }

    /// The ✕ of the Fix timing pill: forgets the fit and the shift kept for the song in this file or app, and shows
    /// the lines at their own times.
    private func forgetLyricsTiming() {
        guard let song = lyricsSong, let original = lyricsOriginal, let source = lyricsFile ?? lyricsApp else { return }
        lyricsStore.removeTiming(for: song, key: LyricsFit.key(original), file: source)
        if lyricsFile != nil {
            let reset = LyricsTiming(shift: 0, mark: Self.timingMark(original))
            lyricsStore.setShift(0, for: song, key: LyricsFit.key(original), file: source, at: reset.at)
            writeLyricsTiming(reset)
        }
        log("lyrics: the saved timing was removed")
        lyricsTimingsRemoved()
    }

    /// Settings removed every fit and shift, or the ✕ removed those of the song: lyrics with times that show go back
    /// to their own times, and the pill to where a click checks them again.
    private func lyricsTimingsRemoved() {
        guard let original = lyricsOriginal, model.lyricsTiming != nil else { return }
        if case let .found(shown) = model.lyrics, shown.timing == .synced { model.lyrics = .found(original) }
        lyricsMoved = false
        model.lyricsShift = 0
        model.lyricsTimingKept = false
        if case .working? = model.lyricsTiming { return updateLyricLine() }
        model.lyricsTiming = lyricsFitCanRun ? .unchecked : .idle
        updateLyricLine()
    }

    /// With the lyrics timing model installed, fits the lyrics of a song that Muskey Player plays onto its vocals, which
    /// times the lines it finds before they are sung, and keeps what the fit found for the next play. Lyrics without
    /// times separate the stems of the whole song for it when the cache doesn't have them, and the heard words time
    /// every line until the fit is done, and the lines that it didn't find after that. Lyrics with times separate the
    /// song too, and the offset that the fit finds turns the Fix timing pill red, or moves the lines after a click.
    private func fitLyrics(_ lyrics: Lyrics, song: String, duration: Double?) {
        lyricsFit?.cancel()
        lyricsFit = nil
        guard AlignerModel.installed, StemModel.installed, playsInFilePlayer, let path = filePlayer.current?.path, let file = lyricsFile else { return }
        let key = LyricsFit.key(lyrics), synced = lyrics.timing == .synced
        // A fit that found too few lines is kept as well, so the file isn't fitted again on every play.
        guard lyricsStore.fit(for: song, key: key, file: file) == nil else { return }
        let texts = lyrics.lines.map(\.text)
        lyricsFitGeneration += 1
        let generation = lyricsFitGeneration
        lyricsFit = Task { @MainActor [weak self] in
            // A fit that ended leaves no task behind, so a click on the pill knows to start one.
            defer { if self?.lyricsFitGeneration == generation { self?.lyricsFit = nil } }
            // Only a check that was clicked shows that it failed. One that started by itself leaves the pill as it was.
            func failed(_ reason: String) {
                guard let self else { return }
                log("lyrics: \(reason)", .notice)
                guard synced, lyricsSong == song, lyricsOriginal == lyrics else { return }
                model.lyricsTiming = lyricsFixManual ? .failed : .unchecked
                lyricsFixManual = false
            }
            // A song of an hour separates in well under half an hour.
            for _ in 0 ..< 1800 where StemsCache.open(for: path) == nil {
                guard let self, !Task.isCancelled, lyricsSong == song else { return }
                if stemsCacheFailed.contains(path) { return failed("not fitted, the separation failed") }
                if stemsCache.path != path { stemsCache.start(path) }
                if synced, lyricsFixManual { model.lyricsTiming = .working(stemsCache.fraction) }
                try? await Task.sleep(for: .seconds(1))
            }
            guard let self, !Task.isCancelled, lyricsSong == song else { return }
            guard let cache = StemsCache.open(for: path) else { return failed("not fitted, the separation took too long") }
            // While one song follows another, the file and the song on the record can be two songs for a moment. The
            // lyrics of one are never fitted onto the vocals of the other, and nothing is kept about it.
            let length = Double(cache.frames) / StemsCache.rate
            guard let duration, abs(length - duration) < 2 else {
                return failed(String(format: "not fitted, the file is %.0f s long and the song %.0f s", length, duration ?? 0))
            }
            if synced, lyricsFixManual { model.lyricsTiming = .working(nil) }
            let started = Date()
            lyricsFitBusy = true
            let fitted = await Task.detached(priority: .utility) { () -> Result<LyricsFit.Outcome?, Error> in
                Result { try LyricsFit.fit(texts, vocals: NotesPipeline.stemSamples(cache, stem: .vocals), rate: StemsCache.rate) }
            }.value
            lyricsFitBusy = false
            guard case let .success(outcome?) = fitted else {
                if case let .failure(error) = fitted { failed("the fit failed: \(error.localizedDescription)") }
                return
            }
            let took = String(format: "%.1f s", Date().timeIntervalSince(started))
            if synced {
                let check = LyricsFit.check(of: lyrics, outcome)
                let offset: Double? = switch check {
                case let .off(offset): offset
                case .right: 0
                case .unclear: nil
                }
                lyricsStore.setFit(LyricsStore.Fit(key: key, file: file, starts: nil, offset: offset), for: song)
                switch check {
                case let .off(offset): log(String(format: "lyrics: their times are off by %+.2f s, by the fit of %d lines in %@", offset, outcome.starts.count, took))
                case .right: log("lyrics: their times hold, by the fit of \(outcome.starts.count) of \(outcome.sung) lines in \(took)")
                case .unclear: log("lyrics: the offset of their times is unclear, by the fit of \(outcome.starts.count) of \(outcome.sung) lines in \(took)")
                }
                guard lyricsSong == song, lyricsOriginal == lyrics else { return }
                let clicked = lyricsFixManual
                lyricsFixManual = false
                model.lyricsTimingKept = true
                switch check {
                case let .off(offset):
                    model.lyricsTiming = .found(offset)
                    if clicked { setLyricsShift(offset) }
                case .right: model.lyricsTiming = .onTime
                case .unclear: model.lyricsTiming = .unknown
                }
            } else {
                lyricsStore.setFit(LyricsStore.Fit(key: key, file: file, starts: outcome.usable ? outcome.starts : [:], offset: nil), for: song)
                guard outcome.usable else {
                    return log("lyrics: the fit found \(outcome.starts.count) of \(outcome.sung) lines in \(took), too few to time them by")
                }
                log("lyrics: \(outcome.starts.count) of \(outcome.sung) lines timed by the fit in \(took)")
                guard lyricsSong == song, case let .found(shown) = model.lyrics, LyricsFit.key(shown) == key else { return }
                lyricsSync.apply(fitted: outcome.starts)
                updateLyricLine()
            }
        }
    }

    /// Whisper as Settings has it: a server, the model on the Mac, or nothing for Apple's speech model.
    private func whisperBackend() -> WhisperBackend? {
        switch prefs.lyricsTranscription {
        case .apple: nil
        case .server: WhisperServer(prefs.whisperServer)
        case .model: WhisperModel.installed ? WhisperModel.shared : nil
        }
    }

    /// The lyrics show their timing as heard once a line starts at a heard word. Lyrics that Whisper wrote keep their
    /// timing, since each line starts where Whisper heard it.
    private func lyricsTimingChanged() {
        if model.lyricsDownloading != lyricsSync.downloading { model.lyricsDownloading = lyricsSync.downloading }
        guard case var .found(lyrics) = model.lyrics, lyrics.timing != .synced, lyrics.timing != .written else { return }
        let timing: Lyrics.Timing = lyricsSync.anchored > 0 ? .heard : .estimated
        guard lyrics.timing != timing else { return }
        lyrics.timing = timing
        model.lyrics = .found(lyrics)
        if timing == .heard { log("lyrics: timed by listening") }
    }

    private func retryLyrics() {
        if let track = model.track { lyricsFinder.forget(track) }
        loadLyrics(again: true)
    }

    /// Add Lyrics, and Edit Lyrics in the panel's menu: a window to paste or edit the lyrics of the song on the
    /// record, which take the place of LRCLIB's for that song. Saving an empty text goes back to LRCLIB's.
    private func editLyrics() {
        guard let track = model.track, let song = LyricsFinder.id(track) else { return }
        var text = lyricsStore.text(for: song) ?? ""
        if text.isEmpty, case let .found(lyrics) = model.lyrics { text = lyrics.text }
        lyricsEditor?.close()
        let editor = LyricsEditorWindowController(song: track.label, text: text) { [weak self] saved in
            guard let self else { return }
            let trimmed = saved.trimmingCharacters(in: .whitespacesAndNewlines)
            lyricsStore.setText(trimmed.isEmpty ? nil : saved, for: song)
            log(trimmed.isEmpty ? "lyrics: removed the added lyrics" : "lyrics: added by hand")
            if lyricsSong == song { loadLyrics(again: true) }
        }
        editor.onClose = { [weak self] in
            self?.lyricsEditor = nil
            self?.updateHoverKeys()
        }
        lyricsEditor = editor
        editor.show()
        updateHoverKeys()
    }

    /// For the log, which never has the song or its words.
    private static func describe(_ state: LyricsState) -> String {
        switch state {
        case let .found(lyrics): "\(lyrics.lines.count) lines, \(lyrics.timing == .synced ? "synced" : lyrics.otherVersion ? "times of another version" : "estimated timing")\(lyrics.source.map { ", from \($0.name)" } ?? "")"
        case .instrumental: "instrumental"
        case .notFound: "not found"
        case .failed: "request failed"
        case .loading: "loading"
        case .none: "no song"
        }
    }

    /// Moves the line sung now along with the song, five times a second while the lyrics show.
    private func updateLyricsClock(shown: Bool) {
        let wanted = shown && model.lyricsShown
        guard wanted != (lyricsClock != nil) else { return }
        lyricsClock?.invalidate()
        lyricsClock = wanted ? Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in self?.updateLyricLine() } : nil
        if !wanted {
            lyricsSync.end()
            setLyricsDelay(false)
        }
    }

    private var droppedLogged = 0
    /// The second of the song that was heard at the last update of the line, which tells a seek back from a new time.
    private var lyricsHeardLast = 0.0

    private func updateLyricLine() {
        guard case let .found(lyrics) = model.lyrics, let position = model.track?.position(at: Date()) else {
            if model.lyricLine != nil { model.lyricLine = nil }
            return
        }
        lyricsSync.mark(position: model.track?.playing == true ? position : nil)
        if model.lyricsSkipped != lyricsSync.inTranscribedPart { model.lyricsSkipped = lyricsSync.inTranscribedPart }
        let times = lyricsSync.times(at: position) ?? lyrics.lines.map(\.time)
        // The stems and the lyrics delay play the song seconds behind, and the line sung is the one that is heard.
        let heard = heardPosition(model.track) ?? position - pitch.stemsDelay
        let waiting = lyricsDelayed ? pitch.delayWaiting.map { Int($0.rounded(.up)) } : nil
        if model.lyricsWaiting != waiting { model.lyricsWaiting = waiting }
        checkSpins()
        // A line lights up a moment before it is sung, the way people read ahead.
        var line = times.lastIndex { $0 <= heard + 0.25 }
        // The lines after the last heard word are placed ahead, and the words that the transcriber hears a few
        // seconds later can move the start of the line that lit up a little later. The highlight then stepped back a
        // line and forward again moments later, so a line that lit up stays lit through a correction of up to 3
        // seconds. A seek back, or a larger correction, still goes back.
        if let shown = model.lyricLine, let new = line, new == shown - 1, shown < times.count,
           heard >= lyricsHeardLast - 0.5, times[shown] - (heard + 0.25) < 3 {
            line = shown
        }
        lyricsHeardLast = heard
        if model.lyricLine != line { model.lyricLine = line }
        logTimingError(times, position: position)
    }

    /// With `--lyrics-plain`, the gap between the heard times and the dropped ones for the lines sung so far, each
    /// time more lines are timed.
    private func logTimingError(_ times: [Double], position: Double) {
        guard let droppedTimes, droppedTimes.count == times.count, lyricsSync.anchored > droppedLogged else { return }
        droppedLogged = lyricsSync.anchored
        let sung = zip(times, droppedTimes).filter { $0.1 >= 0 && $0.1 < position - 3 }
        let errors = sung.map { abs($0.0 - $0.1) }.sorted()
        let signed = sung.map { $0.0 - $0.1 }.sorted()
        guard !errors.isEmpty, let last = sung.last else { return }
        log(String(format: "lyrics: at %.0fs, %d lines timed, error of the lines sung: median %.2fs (signed %+.2fs), %d of %d within 1s, last line %.1fs for %.1fs",
                   position, lyricsSync.anchored, errors[errors.count / 2], signed[signed.count / 2], errors.filter { $0 <= 1 }.count, errors.count,
                   last.0, last.1), .debug)
    }

    /// `--lyrics-lookup "TITLE|ARTIST|ALBUM|SECONDS"` asks the lyrics services for a song's lyrics the way the panel does,
    /// prints what came back and quits, for checking the matching from a terminal.
    private func lookUpLyrics(_ spec: String) {
        let parts = spec.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        let track = NowPlaying.Track(title: parts.first, artist: parts.count > 1 ? parts[1] : nil, album: parts.count > 2 ? parts[2] : nil,
                                     duration: parts.count > 3 ? Double(parts[3]) : nil, elapsed: 0, timestamp: nil, rate: 0, bundleID: nil)
        let cleaned = LyricsFinder.clean(track.title ?? "", artist: track.artist ?? "")
        print("cleaned: \(cleaned.title) | \(cleaned.artist)")
        lyricsFinder.find(track) { state in
            print(Self.describe(state))
            if case let .found(lyrics) = state {
                for line in lyrics.lines.prefix(3) { print(String(format: "%6.2f  %@", line.time, line.text)) }
            }
            exit(0)
        }
    }

    /// `--key-lookup "Title|Artist|Album|Seconds"` asks Noiseblend for the key of that song, with an empty cache, and
    /// prints the answer.
    private func lookUpKeyForTesting(_ spec: String) {
        let parts = spec.split(separator: "|", omittingEmptySubsequences: false).map { $0.isEmpty ? nil : String($0) }
        let track = NowPlaying.Track(title: parts.first ?? nil, artist: parts.count > 1 ? parts[1] : nil, album: parts.count > 2 ? parts[2] : nil,
                                     duration: parts.count > 3 ? parts[3].flatMap(Double.init) : nil, elapsed: 0, timestamp: nil, rate: 0, bundleID: nil)
        let cleaned = KeyLookup.clean(track.title ?? "", artist: track.artist ?? "")
        print("sent: \(cleaned.title) | \(cleaned.artist)")
        let lookup = KeyLookup(url: FileManager.default.temporaryDirectory.appending(path: "muskey-key-lookup-\(UUID().uuidString).json"))
        lookup.log.echo = { print($0) }
        lookup.find(track) { key in
            print(key.map { "key: \($0.name) (\($0.camelot))" } ?? "no key")
            exit(0)
        }
    }

    /// `--tempo FILE` finds the tempo of the part of FILE that a listen would hear: `--seconds` (20 by default) from
    /// `--tempo-at` (45 by default). Prints the tempo and quits.
    /// `--key-file PATH` prints the key and the tempo that a listen reads from a song's file, and how long it took.
    private func keyFileForTesting(_ path: String) {
        let started = Date()
        guard let read = KeyAnalyzer.read(path) else {
            print("can't read \(path)")
            exit(1)
        }
        let key = DetectedKey(read.result)
        print(String(format: "key: %@  strength %.3f  peak %.3f  tempo %@  %.1f s of song in %.2f s", key?.name ?? "none", read.result.strength, read.peak,
                     read.tempo.map { String(format: "%.1f BPM", $0.bpm) } ?? "none", read.seconds, Date().timeIntervalSince(started)))
        exit(0)
    }

    private func tempoForTesting(_ path: String) {
        let seconds = Self.stringOption("--seconds").flatMap(Double.init) ?? 20
        let start = Self.stringOption("--tempo-at").flatMap(Double.init) ?? 45
        exit(TempoDetector.printTempo(of: path, from: start, seconds: seconds))
    }

    /// `--lyrics-test FILE` plays a made-up song with the lyrics in FILE (LRC, or plain text for estimated timing),
    /// from `--lyrics-at` seconds or from `--lyrics-since`, and opens the lyrics, for testing them where nothing plays. `--lyrics-test failed`
    /// starts on a request that failed, and its Retry asks LRCLIB for the made-up song.
    private static let lyricsTest: (track: NowPlaying.Track, state: LyricsState)? = {
        guard let path = TestFlags.value("--lyrics-test") else { return nil }
        let text = path == "failed" ? "" : (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        // `--lyrics-since TIME` starts the made-up song at that Unix time, to line it up with a file that afplay plays.
        let since = TestFlags.value("--lyrics-since").flatMap(Double.init).map { Date().timeIntervalSince1970 - $0 }
        let start = since ?? TestFlags.value("--lyrics-at").flatMap(Double.init) ?? 0
        let lyrics = Lyrics.parse(lrc: text) ?? Lyrics.estimate(plain: text, duration: 200)
        let duration = max(200, (lyrics?.lines.last?.time ?? 0) + 20)
        let track = NowPlaying.Track(title: "Test Song", artist: "Muskey", album: "Tests", duration: duration, elapsed: start,
                                     timestamp: Date().timeIntervalSince1970, rate: 1, bundleID: nil)
        return (track, path == "failed" ? .failed : lyrics.map { .found($0) } ?? .notFound)
    }()

    /// Holding Option with the pointer over the HUD flips the keys to the other mode. Without Accessibility
    /// the app gets no modifier changes from other apps, so it reads the modifiers 30 times a second while the HUD
    /// is up.
    private func watchOption(_ shown: Bool) {
        optionWatch?.invalidate()
        optionWatch = nil
        guard shown else {
            model.accidentals = false
            return model.flipped = false
        }
        optionWatch = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            guard let self else { return }
            let flags = NSEvent.modifierFlags
            // Only with the pointer over the HUD: Option held while typing in another app flipped the keys out of sight.
            let flipped = flags.contains(.option) && !flags.contains(.command) && model.key != nil && model.hovering
            if model.flipped != flipped { model.flipped = flipped }
            let accidentals = flags.contains(.shift) && !flags.contains(.command) && !flags.contains(.control) && model.key != nil && model.hovering
            if model.accidentals != accidentals { model.accidentals = accidentals }
        }
    }

    /// While the pointer is over a HUD that shows a key, its keys work without the HUD having keyboard focus,
    /// as hotkeys that go away when the pointer leaves.
    /// `--log-keys` logs the hover over the HUD and every key that reaches it, for testing the keys from a script.
    private static let logKeys = TestFlags.has("--log-keys")

    /// The key hints, the stems' number keys and the tempo keycaps show only with the pointer over the HUD. The keys
    /// also work while the HUD holds the keyboard, but the HUD stays compact then, as it does whenever the pointer is
    /// away from it.
    private func updateKeysActive() {
        let active = model.hovering
        if model.keysActive != active { model.keysActive = active }
    }

    private var hoverKeysForLyrics = false
    private var hoverKeysForStems = false
    private var hoverKeysForKaraoke = false
    private var hoverKeysForSpeed = false
    private var hoverKeysForSeek = false
    private var hoverKeysForRestart = false
    private var hoverKeysForSave = false
    private var hoverKeysForRecord = false
    private var hoverKeysForWaveform = false
    private var hoverKeysForBars = false
    private var hoverKeysForQueue = false
    private var hoverKeysForAlbum = false
    private var hoverKeysForRecents = false
    private var hoverKeysForTags = false
    /// The library in the HUD shows Downloads, whose cells take the letters, digits and arrows.
    private var hoverKeysForDownloads = false
    /// A cell of the Downloads tab is edited, so the keys over the HUD in the library type into it instead.
    private var tagsTyping = false {
        didSet { if tagsTyping != oldValue { updateHoverKeys() } }
    }
    private var hoverKeysForChords = false
    private var hoverKeysForLockChord = false
    private var hoverKeysForLoopEnd = false
    private var hoverKeysForNotes = false
    private var hoverKeysForKey = false
    /// The clipboard when the keys were registered: ⌘V over the HUD is a key only while it holds files or a link.
    private var hoverKeysPasteboard = 0
    /// A save leaves the HUD only Escape, and the shortcuts only Escape and ?, which close them.
    private var hoverKeysLock = HoverKeysLock.none
    /// The key that types ? in the keyboard layout that was selected when the keys were registered.
    private var hoverKeysQuestion: LayoutKey?
    private enum HoverKeysLock { case none, saving, opening, shortcuts, mic, library }
    private var overRecordChange: AnyCancellable?
    private var recordRestChange: AnyCancellable?
    private var loopEndChange: AnyCancellable?
    private var waveHoverChange: AnyCancellable?
    private var barsChange: AnyCancellable?
    private var lockChange: AnyCancellable?
    private var keyChange: AnyCancellable?
    private var heldGlassChange: AnyCancellable?

    /// Open File… or Open URL… is open. Its text would otherwise reach the keys over the HUD, which are global
    /// hotkeys, whenever the pointer rests on the HUD.
    private var dialogOpen = false {
        didSet {
            guard dialogOpen != oldValue else { return }
            updateHoverKeys()
            // The mini player's panel is made the first time it shows, and only then has keys to take back.
            if dialogOpen { miniKeys = [] } else if prefs.miniPlayer { updateMiniKeys() }
        }
    }

    private func updateHoverKeys() {
        let downloadsView = MainActor.assumeIsolated { model.libraryShown && model.library.view == .downloads }
        let settingsWanted = model.hovering && model.shown && !dialogOpen
        if settingsWanted != (settingsKey != nil) {
            settingsKey = settingsWanted ? try? HotKey(keyCode: kVK_ANSI_Comma, modifiers: cmdKey, action: { [weak self] in self?.showSettings() }) : nil
        }
        let lock: HoverKeysLock = model.mic != nil ? .mic : model.saving != nil ? .saving : model.libraryShown ? .library
            : model.opening != nil ? .opening : model.shortcuts ? .shortcuts : .none
        // A listen that has no estimate yet leaves the HUD without a key. The keys that play, skip and move the song
        // work from the start, and the ones that change the key, the instruments or the tempo wait for the key.
        let keyed = model.key != nil
        let pasteboard = NSPasteboard.general.changeCount
        // A listen that found no key still leaves the HUD to play, pause and skip the song.
        let wanted = model.hovering && model.shown && (model.mic != nil || model.picking || [.done, .listening, .idle, .failed].contains(model.phase))
            && lyricsEditor == nil && !dialogOpen && !loopTyping && !tagsTyping
        // The lyrics take fewer keys than the key row, so the keys change when the panel does.
        guard wanted == hoverKeys.isEmpty
            || (wanted && (hoverKeysForKey != keyed || hoverKeysPasteboard != pasteboard
                || hoverKeysForLyrics != model.lyricsShown || hoverKeysForStems != model.stemsAvailable || hoverKeysForKaraoke != model.lyricsFocus
                || hoverKeysForSpeed != model.speedAdjustable || hoverKeysForSeek != model.seekable
                || hoverKeysForRestart != model.restartable || hoverKeysForSave != model.savable
                || hoverKeysForRecord != model.overRecord || hoverKeysForWaveform != model.wave.hovered || hoverKeysForBars != waveformNumbersBars
                || hoverKeysForQueue != model.queueShown || hoverKeysForAlbum != model.albumShown || hoverKeysForRecents != model.recentsFlipped
                || hoverKeysForTags != (model.tagsDraft != nil) || hoverKeysForLoopEnd != (model.wave.loopEnd != nil)
                || hoverKeysForDownloads != downloadsView
                || hoverKeysForChords != !model.chords.isEmpty || hoverKeysForNotes != (model.notesPicking != nil) || hoverKeysLock != lock || hoverKeysQuestion != LayoutKey.questionMark
                || hoverKeysForLockChord != model.lockChord))
        else { return }
        if Self.logKeys, wanted == hoverKeys.isEmpty { log("keys over the HUD \(wanted ? "on" : "off")", .debug) }
        guard wanted else {
            hoverActions = [:]
            return hoverKeys = [:]
        }
        // The keys are gathered first and compared with the ones registered: a pointer that crosses from the record
        // to the waveform changes a handful of them, and registering all of them again took 60 to 90 calls each time.
        var next: [HoverKey: () -> Void] = [:]
        func add(_ code: Int, _ modifiers: Int, _ kind: String = "key", _ action: (() -> Void)? = nil) {
            // A key that two lists add is registered once.
            guard !next.keys.contains(where: { $0.code == code && $0.modifiers == modifiers }) else { return }
            next[HoverKey(code: code, modifiers: modifiers, kind: kind)] = action ?? { [weak self] in
                _ = self?.pressKey(code, shift: modifiers & shiftKey != 0, option: modifiers & optionKey != 0)
            }
        }
        defer { registerHoverKeys(next) }
        hoverKeysForKey = keyed
        hoverKeysPasteboard = pasteboard
        hoverKeysForLyrics = model.lyricsShown
        hoverKeysForStems = model.stemsAvailable
        hoverKeysForKaraoke = model.lyricsFocus
        hoverKeysForSpeed = model.speedAdjustable
        hoverKeysForSeek = model.seekable
        hoverKeysForRestart = model.restartable
        hoverKeysForSave = model.savable
        hoverKeysForRecord = model.overRecord
        hoverKeysForWaveform = model.wave.hovered
        hoverKeysForBars = waveformNumbersBars
        hoverKeysForQueue = model.queueShown
        hoverKeysForAlbum = model.albumShown
        hoverKeysForRecents = model.recentsFlipped
        hoverKeysForTags = model.tagsDraft != nil
        hoverKeysForDownloads = downloadsView
        hoverKeysForLoopEnd = model.wave.loopEnd != nil
        hoverKeysForChords = !model.chords.isEmpty
        hoverKeysForLockChord = model.lockChord
        hoverKeysForNotes = model.notesPicking != nil
        hoverKeysLock = lock
        hoverKeysQuestion = LayoutKey.questionMark
        let question = hoverKeysQuestion.map { [($0.code, $0.modifiers)] } ?? []
        // Albums takes its own keys, the keys of Artists and Recents with them, Space, N and P for the song that
        // plays, and ⌘L or ⌘W closes it.
        if lock == .library {
            // Downloads types into its cells, so the keys reach the HUD's key events and the table, and only the
            // ones that close the library stay here.
            if downloadsView {
                add(kVK_ANSI_L, cmdKey, "close albums") { [weak self] in self?.closeAlbums() }
                add(kVK_ANSI_W, cmdKey, "close albums") { [weak self] in self?.closeAlbums() }
                add(kVK_ANSI_C, cmdKey | optionKey, "home") { [weak self] in self?.panel.returnHome() }
                return
            }
            let keys = [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow, kVK_Tab].flatMap { [($0, 0), ($0, shiftKey)] }
                + [(kVK_UpArrow, optionKey), (kVK_DownArrow, optionKey)]
                + ([kVK_Home, kVK_End, kVK_Return, kVK_ANSI_KeypadEnter, kVK_Escape, kVK_ANSI_S, kVK_ANSI_O, kVK_ANSI_T, kVK_Space, kVK_ANSI_N,
                    kVK_ANSI_P, kVK_Delete, kVK_ForwardDelete] + Self.digitKeys[1 ... LibraryView.allCases.count]).map { ($0, 0) }
            for (code, modifiers) in keys { add(code, modifiers) }
            // A kind of their own, since a key is registered again only when its kind changes, and ⌘L opens Albums
            // once it closes.
            add(kVK_ANSI_L, cmdKey, "close albums") { [weak self] in self?.closeAlbums() }
            add(kVK_ANSI_W, cmdKey, "close albums") { [weak self] in self?.closeAlbums() }
            add(kVK_ANSI_J, 0, "jump") { [weak self] in self?.toggleJump() }
            add(kVK_ANSI_C, cmdKey | optionKey, "home") { [weak self] in self?.panel.returnHome() }
            return
        }
        if lock != .none {
            // A recording takes Space, Return and Escape, and the other keys reach the app in front.
            let keys = lock == .mic ? [(kVK_Space, 0), (kVK_Return, 0), (kVK_ANSI_KeypadEnter, 0), (kVK_Escape, 0)] : lock == .shortcuts ? [(kVK_Escape, 0)] + question
                : lock == .opening ? [(kVK_Escape, 0), (kVK_Delete, 0)] : [(kVK_Escape, 0)]
            for (code, modifiers) in keys { add(code, modifiers) }
            // Another song can still be opened in place of the one that opens.
            if lock == .opening {
                add(kVK_ANSI_O, cmdKey, "open") { [weak self] in self?.openFile() }
                add(kVK_ANSI_U, cmdKey, "link") { [weak self] in self?.openLocation() }
                add(kVK_ANSI_V, cmdKey, "paste") { [weak self] in _ = self?.pasteSongs() }
            }
            return
        }
        // The stem picker of T takes only its own keys and Space.
        if let picking = model.notesPicking {
            // Tab picks the whole song or the region loop.
            let keys = [kVK_Escape, kVK_ANSI_T, kVK_Return, kVK_ANSI_KeypadEnter, kVK_Space] + Self.digitKeys[1 ... picking.stems.count]
                + (picking.region == nil ? [] : [kVK_Tab])
            for code in keys { add(code, 0) }
            // ⌥↩ captures the rest of a song from another app before transcribing it.
            if picking.heard != nil { add(kVK_Return, optionKey) }
            return
        }
        let modifiers = [0, shiftKey, optionKey, optionKey | shiftKey]
        // ? shows the shortcuts.
        var keys: [(Int, Int)] = [kVK_Escape, kVK_Space, kVK_ANSI_N, kVK_ANSI_P].map { ($0, 0) } + question
        if keyed { keys += [kVK_ANSI_K, kVK_ANSI_L, kVK_ANSI_S].map { ($0, 0) } + [(kVK_ANSI_W, 0), (kVK_ANSI_W, optionKey)] }
        // After K, the second key of a lock: K, T or I, which karaoke takes too.
        if model.lockChord { keys += [kVK_ANSI_K, kVK_ANSI_T, kVK_ANSI_I].map { ($0, 0) } }
        // Y likes and X dislikes the song that plays in a preset.
        if model.verdictShown { keys += [kVK_ANSI_Y, kVK_ANSI_X].map { ($0, 0) } }
        if model.seekable || model.loop != nil { keys += [(kVK_ANSI_R, 0), (kVK_ANSI_R, optionKey), (kVK_ANSI_R, shiftKey)] }
        // Over the tab of an end of the region loop, the arrows nudge it.
        if model.loop != nil, model.wave.loopEnd != nil { keys += [kVK_LeftArrow, kVK_RightArrow].flatMap { [($0, 0), ($0, optionKey)] } }
        // Q shows the queue, which takes the arrows, Return and Delete while it shows, and M the mini player.
        if !model.lyricsFocus { keys += (model.otherPlayer ? [] : [(kVK_ANSI_Q, 0)]) + [(kVK_ANSI_T, 0), (kVK_ANSI_J, 0)] }
        keys.append((kVK_ANSI_M, 0))
        if model.tagsDraft != nil { keys += [kVK_Tab, kVK_Return, kVK_ANSI_KeypadEnter].map { ($0, 0) } }
        if model.recentsFlipped { keys += [kVK_UpArrow, kVK_DownArrow, kVK_Return, kVK_ANSI_KeypadEnter, kVK_Delete, kVK_ForwardDelete].map { ($0, 0) } }
        if model.albumShown { keys += [kVK_UpArrow, kVK_DownArrow, kVK_Return, kVK_ANSI_KeypadEnter].map { ($0, 0) } }
        if model.queueShown {
            keys += [kVK_UpArrow, kVK_DownArrow].flatMap { [($0, 0), ($0, shiftKey)] }
            keys += [kVK_Return, kVK_ANSI_KeypadEnter, kVK_Delete, kVK_ForwardDelete].map { ($0, 0) }
        }
        if keyed, model.stemsAvailable {
            // V mutes the vocals or plays them again, in every layout.
            keys += Self.stemKeys.prefix(Stem.shown.count).flatMap { code in [(code, 0), (code, optionKey)] } + [(kVK_ANSI_0, 0), (kVK_ANSI_V, 0)]
        }
        // A song in Muskey Player plays slower, faster or at its own tempo.
        if keyed, model.speedAdjustable { keys += Self.speedKeys.keys.map { ($0, 0) } }
        // Return shows the lyrics large, or back at their usual size, and the arrows seek while a seek is instant.
        if keyed, model.lyricsShown { keys += [kVK_Return, kVK_ANSI_KeypadEnter].map { ($0, 0) } }
        if model.lyricsShown, model.seekable { keys += [kVK_LeftArrow, kVK_RightArrow].map { ($0, 0) } }
        // Over the chords, the arrows transpose, and with Option they move the capo.
        if model.lyricsShown, !model.chords.isEmpty { keys += [kVK_LeftArrow, kVK_RightArrow].flatMap { [($0, 0), ($0, optionKey)] } }
        // Karaoke seeks with the number keys, and 0 starts the song over in every player.
        if model.lyricsFocus, model.seekable { keys += Self.digitKeys.map { ($0, 0) } }
        if model.lyricsFocus, model.restartable { keys.append((kVK_ANSI_0, 0)) }
        // The key row, and karaoke, change the key by its letter.
        if keyed, !model.lyricsShown || model.lyricsFocus {
            keys += Self.letters.keys.flatMap { code in modifiers.map { (code, $0) } }
            keys += [kVK_Delete, kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow].map { ($0, 0) }
        }
        // Over the record, the arrows and the numbers move the song, and 0 starts it over.
        if model.overRecord, model.seekable { keys += [kVK_LeftArrow, kVK_RightArrow].map { ($0, 0) } }
        if model.overRecord { keys += Self.digitKeys.dropFirst().map { ($0, 0) } }
        if model.overRecord, model.restartable { keys.append((kVK_ANSI_0, 0)) }
        // Over the waveform, the arrows, 0 and the numbers of its bars move the song too, and do nothing while it can't move.
        if model.wave.hovered { keys += [kVK_LeftArrow, kVK_RightArrow, kVK_ANSI_0].map { ($0, 0) } }
        if model.wave.hovered, waveformNumbersBars { keys += Self.digitKeys.dropFirst().map { ($0, 0) } }
        for (code, modifiers) in keys { add(code, modifiers) }
        if keyed { add(kVK_ANSI_K, cmdKey, "karaoke") { [weak self] in self?.toggleKaraoke() } }
        // ⌘+ and ⌘− zoom the waveform in and out, with or without Shift for the +, and ⌘0 shows the whole song.
        if keyed {
            for (code, modifiers, factor) in [(kVK_ANSI_Equal, cmdKey, 1.5), (kVK_ANSI_Equal, cmdKey | shiftKey, 1.5), (kVK_ANSI_Minus, cmdKey, 1 / 1.5), (kVK_ANSI_0, cmdKey, 0)] {
                add(code, modifiers, "zoom") { [weak self] in self?.zoomWaveform(factor) }
            }
        }
        if model.savable { add(kVK_ANSI_S, cmdKey, "save") { [weak self] in self?.saveSong() } }
        // ⌘I on the back of the record: the tags of the highlighted song of Recents or of the album, or of the whole album.
        if model.recentsFlipped || model.albumShown { add(kVK_ANSI_I, cmdKey, "edit tags") { [weak self] in self?.editBackTags() } }
        if keyed { add(kVK_Delete, cmdKey, "reset") { [weak self] in self?.resetAll() } }
        // ⌘V over the HUD plays the files or the link on the clipboard. A clipboard with other text leaves ⌘V to the
        // app in front.
        // The clipboard is read once for each change of it, since the app that owns it is asked for its data.
        if pastedSongs?.count != pasteboard { pastedSongs = (pasteboard, !Self.pastedURLs().isEmpty) }
        let pasted = pastedSongs?.has ?? false
        if pasted { add(kVK_ANSI_V, cmdKey, "paste") { [weak self] in _ = self?.pasteSongs() } }
        add(kVK_ANSI_O, cmdKey, "open") { [weak self] in self?.openFile() }
        add(kVK_ANSI_U, cmdKey, "link") { [weak self] in self?.openLocation() }
        add(kVK_ANSI_L, cmdKey, "albums") { [weak self] in self?.showAlbums() }
        // ⌘M folds the HUD, or the library that holds it, into the mini player.
        add(kVK_ANSI_M, cmdKey, "mini player") { [weak self] in self?.minimizeToMini(fromLibrary: self?.panel.docked ?? false) }
        // ⇧⌘O, ⇧⌘U and ⇧⌘V add to the queue.
        add(kVK_ANSI_O, cmdKey | shiftKey, "add file") { [weak self] in self?.addFiles() }
        add(kVK_ANSI_U, cmdKey | shiftKey, "add link") { [weak self] in self?.addLocation() }
        if pasted { add(kVK_ANSI_V, cmdKey | shiftKey, "add copied") { [weak self] in _ = self?.addCopied() } }
        if model.queueShown {
            add(kVK_ANSI_A, cmdKey, "select all") { [weak self] in
                guard let self else { return }
                model.queueSelection = Set(model.queue.map(\.id))
            }
        }
        add(kVK_ANSI_C, cmdKey | optionKey, "home") { [weak self] in self?.panel.returnHome() }
    }

    /// A key over the HUD: its code and modifiers, and what it does, since one key can do another thing in another state.
    private struct HoverKey: Hashable {
        let code: Int, modifiers: Int
        let kind: String
    }

    /// Whether the clipboard holds songs, read at its last change.
    private var pastedSongs: (count: Int, has: Bool)?

    /// Registers the keys that weren't registered yet and frees the ones that are no longer wanted.
    /// A key that waits for its hold counts as released when its hotkey goes, since its release would never arrive.
    private func registerHoverKeys(_ next: [HoverKey: () -> Void]) {
        hoverActions = next
        for key in hoverKeys.keys where next[key] == nil {
            hoverKeys[key] = nil
            if heldKey?.code == key.code { releaseKey(key.code) }
        }
        for (key, action) in next where hoverKeys[key] == nil {
            let code = key.code
            hoverKeys[key] = try? HotKey(keyCode: code, modifiers: key.modifiers, action: action, release: { [weak self] in self?.releaseKey(code) })
        }
    }

    /// Starts, changes or stops the pitch change. While the picker is open, going back to the original key keeps
    /// the tap running, so picking another key right after doesn't rebuild it.
    /// `byPerson` is false for a shift that moves a new song to the kept key; a key that a person picks becomes
    /// the kept key, and ends the moving of a new song.
    private func setShift(_ semitones: Int, relative: Bool? = nil, byPerson: Bool = true) {
        let semitones = min(max(semitones, Shift.range.lowerBound), Shift.range.upperBound)
        model.pitchFailed = false
        model.shift = semitones
        if let relative { model.relative = relative }
        if Self.logKeys { log("heard \(model.heard?.name ?? "no key"), \(Shift.text(semitones))", .debug) }
        pitch.semitones = semitones
        if byPerson {
            model.moved = nil
            model.pending = nil
            // A key picked while the listen still runs is the key the song stays in: if the final estimate finds
            // another key, the shift changes and the key doesn't.
            if state == .listening, let heard = model.heard {
                follow = heard
                followApplied = true
                followByPerson = true
                log("picked \(heard.name) during the listen, from an estimate of \(model.key?.name ?? "no key")")
            } else {
                follow = nil
            }
            if model.keepKey, let heard = model.heard { keptKey = heard }
        }
        refreshStatus()
        syncPlayerPitch()
        if pitchWanted, !pitch.running {
            startPitch()
        } else if !pitchWanted, !model.picking, follow == nil, pitch.running {
            pitch.stopSmoothly { [self] in logShift() }
        }
    }

    /// The pitch change runs for a shift, for the stems, for the lyrics delay, which play through the same output, and
    /// for a song that Muskey Player plays faster or slower, which it keeps in its key.
    /// Stops the pitch change once nothing needs it and no key row shows, as after a slowed song caught up.
    private func stopPitchIfUnwanted() {
        if !pitchWanted, !model.picking, follow == nil, pitch.running { pitch.stopSmoothly { [self] in logShift() } }
    }

    /// The slowing of another player's song needs the pitch change until the output has caught up with the player.
    private var pitchWanted: Bool { changesNeedPitch || phoneHearsMac }
    /// A change to the song needs the pitch change: a key, instruments, delayed lyrics, a tempo correction or a slowed
    /// song. A phone that listens keeps it running without a change, and a new song then gets its key read.
    private var changesNeedPitch: Bool {
        model.shift != 0 || model.stemsEngaged || lyricsDelayed || pitch.correction != 0 || slow.active
    }

    /// The speed of the song as the tap hears it: Muskey Player's speed while its song is the one that plays. A song
    /// from another player plays at its own speed, and only the output slows it down.
    private var playedSpeed: Double { playsInFilePlayer ? filePlayer.speed : 1 }
    /// The speed of the song that plays: Muskey Player's, or the one that another player's song is slowed down to.
    private var currentSpeed: Double { playsInFilePlayer ? filePlayer.speed : slow.speed }
    private var playsInFilePlayer: Bool { filePlayer.hasSong && nowPlaying.player?.bundleID == FilePlayer.bundleID }
    /// The pitch change hears only Muskey Player while it plays the song, so other sounds play as they are.
    private var heardProcess: pid_t? { playsInFilePlayer ? filePlayer.pid : nil }
    /// A song from another player can be slowed down while the player moves its songs, which keeps the output in step
    /// with it, and while it isn't recorded for a save.
    private var slowable: Bool {
        guard let player = nowPlaying.player, player.title?.isEmpty == false, (player.duration ?? 0) > 0, let id = player.bundleID,
              id != FilePlayer.bundleID, !unseekable.contains(id), songRecording == nil
        else { return false }
        return true
    }
    /// The fastest speed: a song from another player can only be slowed down, since the player plays it as fast as it
    /// comes.
    private var fastestSpeed: Double { playsInFilePlayer ? 1.5 : 1 }
    /// The speed that the listens running now hear the song at.
    private var heardSpeed = 1.0

    /// Retry on the red tempo pill: the player gets its moves tried again from the first way, and the song is slowed
    /// to the speed that was asked for.
    private func retrySlowing() {
        guard let wanted = model.slowFailed else { return }
        model.slowFailed = nil
        if let id = slowFailedPlayer {
            unseekable.remove(id)
            seekPaths[id] = nil
        }
        log(String(format: "slow: retry at %.0f%%", wanted * 100))
        syncSeekable()
        syncSpeed()
        playSpeed(wanted)
    }

    /// The keys of the tempo, for a song in Muskey Player.
    private static let speedKeys = [kVK_ANSI_LeftBracket: -1, kVK_ANSI_RightBracket: 1, kVK_ANSI_Equal: 0]

    /// The tempo keys and pills: 5 % slower or faster, from 50 % to 150 %, or the song's own tempo with 0.
    private func changeSpeed(by step: Int) {
        playSpeed(step == 0 ? 1 : min(max(((currentSpeed * 20).rounded() + Double(step)) / 20, 0.5), fastestSpeed))
    }

    /// `--speed S` plays the first song that Muskey Player opens at that speed, for testing the correction.
    private var testSpeed = TestFlags.value("--speed").flatMap(Double.init)

    private func playSpeed(_ target: Double) {
        guard model.speedAdjustable, target != currentSpeed else { return }
        model.slowFailed = nil
        if playsInFilePlayer {
            filePlayer.setSpeed(target)
        } else if let player = nowPlaying.player {
            // Slowing another app's song plays it through the pitch change, which hears the system's audio.
            guard AudioCapturePermission.granted else {
                return withCapture(.tempo, refused: { [self] in
                    slowFailedPlayer = player.bundleID
                    model.slowFailed = target
                }) { [self] in playSpeed(target) }
            }
            slowedPlayer = player.bundleID
            slow.setSpeed(target, track: player)
        }
        log(String(format: "tempo %.0f%%", target * 100))
        // A change of the tempo while Lock Tempo is on is the one that the next songs get.
        if keptSpeed != nil { keptSpeed = target }
        syncSpeed()
    }

    /// Muskey Player's speed, and the correction that keeps its song in its key. The pitch change hears every app, so
    /// the correction applies only while Muskey Player is the player that macOS shows as playing.
    private func syncSpeed() {
        defer {
            syncStemsCache()
            if phoneListening { syncPhone() }
            syncPlayerPitch()
        }
        if pitch.heardProcess != heardProcess { pitch.heardProcess = heardProcess }
        // Another player taking over, or a save that records the song, ends the slowing: the output jumps to the player.
        if slow.active, nowPlaying.player?.bundleID != slowedPlayer || songRecording != nil {
            slow.stop(songRecording != nil ? "the song is recorded for a save" : "another player plays")
        }
        // The red tempo pill belongs to the player that couldn't be slowed.
        if model.slowFailed != nil, let id = nowPlaying.player?.bundleID, id != slowFailedPlayer { model.slowFailed = nil }
        let adjustable = playsInFilePlayer || slowable || slow.active
        if model.speedAdjustable != adjustable {
            model.speedAdjustable = adjustable
            log("tempo keys \(adjustable ? "on" : "off") (playing: \(nowPlaying.track?.bundleID ?? "nothing"))", .debug)
            updateHoverKeys()
            if adjustable, let speed = testSpeed {
                testSpeed = nil
                DispatchQueue.main.async { [self] in playSpeed(speed) }
            } else if adjustable, keptSpeed != nil {
                // A player whose song can only be slowed once its length is known gets the kept tempo then.
                DispatchQueue.main.async { [self] in applyKept() }
            }
        }
        if model.speed != currentSpeed {
            model.speed = currentSpeed
            syncSavable()
        }
        if model.fastestSpeed != fastestSpeed { model.fastestSpeed = fastestSpeed }
        let speed = playedSpeed
        if speed != heardSpeed {
            heardSpeed = speed
            // A listen hears the song at one speed, so one that runs starts over at the new speed, with its whole
            // length ahead of it. A key from the few seconds left would be stored with the song.
            if let analyzer {
                analyzer.play(at: speed)
                startedAt = Date()
                log("the listen starts over at the new speed")
            }
            if autoTap != nil || autoAnalyzer != nil {
                cancelAutoListen()
                autoListenIfNeeded()
            }
        }
        lyricsSync.hearsSong = speed == 1 && !slow.active
        // The output reads a slowed song from another player as a record played slower, which the correction undoes.
        let read = playsInFilePlayer ? speed : slow.active ? slow.readSpeed : 1
        let correction = read == 1 ? 0 : -12 * log2(read)
        guard correction != pitch.correction else { return }
        // The stems and the lyrics delay play the song seconds behind the player, and the shifter keeps the old
        // correction for the part captured before this moment (`ps_set_correction`).
        log(String(format: "tempo correction of %+.2f semitones", correction))
        pitch.correction = correction
        updateWatching(shown: model.shown)
        if pitchWanted, !pitch.running {
            // Another app's song that takes over never asks for the permission, whatever the last song played with.
            if stemsAllowed { startPitch() }
        } else if !pitchWanted, !model.picking, follow == nil, pitch.running {
            pitch.stopSmoothly { [self] in logShift() }
        }
    }

    /// A song from another app plays this far behind itself while Whisper writes its lyrics.
    private static let lyricsLead = 30.0
    private var lyricsDelayed = false

    /// While Whisper writes the lyrics, the song plays 30 seconds behind, so each line is written before it is heard.
    /// Until then the song plays as it is, and the lyrics count down to the step back. The delay ends with the lyrics.
    private func setLyricsDelay(_ on: Bool) {
        guard on != lyricsDelayed else { return }
        lyricsDelayed = on
        syncSeekable()
        // The delay holds the stems until it steps back, so karaoke's silent countdown would outlast it: the song plays
        // from its start as it is, under Whisper's countdown.
        if on, karaokeRestart != nil {
            log("karaoke: Whisper writes the lyrics of the start, the song plays during its countdown")
            endKaraokeRestart()
        }
        pitch.lyricsDelay = on ? Self.lyricsLead : 0
        log(on ? "lyrics: the song plays 30 seconds behind while Whisper writes them" : "lyrics: the song plays without the delay")
        if !on, model.lyricsWaiting != nil { model.lyricsWaiting = nil }
        updateWatching(shown: model.shown)
        if pitchWanted, !pitch.running {
            startPitch()
        } else if !pitchWanted, !model.picking, follow == nil, pitch.running {
            pitch.stopSmoothly { [self] in logShift() }
        }
    }

    /// Without the permission the tap would hear silence while still muting the Mac, so it is checked first. A song in
    /// Muskey Player then gets its key change and its tempo correction from the player itself, and Muskey doesn't ask.
    private func startPitch() {
        if !AudioCapturePermission.granted {
            if playerShiftable, !pitchNeedsCapture { return syncPlayerPitch() }
            if stemsInPlayer {
                // Another app's song took over from the one whose stems Muskey Player played, which end here. They never
                // ask for the permission.
                syncPlayerPitch()
                guard pitchWanted else { return }
            }
        }
        switch AudioCapturePermission.status {
        case .granted:
            syncPlayerPitch()
            do {
                let started = CACurrentMediaTime()
                pitch.heardProcess = heardProcess
                try pitch.start()
                log(String(format: "pitch change started (%.0f ms to build%@)", (CACurrentMediaTime() - started) * 1000,
                           pitch.hearsOneProcess ? ", hearing only Muskey Player" : ""), .notice)
            } catch {
                pitchFailed("\(error)")
            }
        case .denied:
            pitchRefused()
        case .undetermined:
            AudioCapturePermission.request { [self] granted in
                guard pitchWanted, !pitch.running else { return }
                granted ? startPitch() : pitchRefused()
            }
        }
    }

    /// Delayed lyrics, a phone that hears the Mac and a slowed song from another app play through the pitch change, which
    /// hears the system's audio. Muskey Player can't play them.
    private var pitchNeedsCapture: Bool { lyricsDelayed || phoneHearsMac || slow.active }
    /// The song plays in Muskey Player, which can change its key and play its stems itself, also while Now Playing still
    /// names the last song, or names none for a moment between two songs.
    private var playerShiftable: Bool {
        filePlayer.hasSong && (playsInFilePlayer || fileStarting || nowPlaying.player?.title?.isEmpty != false)
    }
    /// The pitch change runs, or Muskey Player changes the key of its song or plays its stems itself.
    private var pitchActive: Bool { pitch.running || filePlayer.pitchCents != 0 || stemsInPlayer }
    /// The stems of the song can play: through the pitch change, or in Muskey Player.
    private var stemsAllowed: Bool { AudioCapturePermission.granted || playerShiftable }

    /// While Muskey can't record the system's audio, Muskey Player shifts its song by the key change, and by the
    /// correction that keeps the song in its key at another tempo. 0 once the pitch change runs, which hears the player.
    private func syncPlayerPitch() {
        // Runs on every Now Playing update, so the permission, which asks tccd, is read only while the player has a song.
        guard filePlayer.hasSong || filePlayer.pitchCents != 0 || stemsInPlayer else { return }
        let granted = AudioCapturePermission.granted, alone = !pitch.running && !granted, shifts = filePlayer.hasSong && alone
        let handsOver = granted && filePlayer.hasSong && (filePlayer.pitchCents != 0 || stemsInPlayer)
        filePlayer.setPitch(shifts ? Int(((Double(model.shift) + pitch.correction) * 100).rounded()) : 0)
        if stemsInPlayer, alone, !playerShiftable {
            // Another app plays its song now, whose stems would need the permission. A song change never asks for it.
            log("stems: Muskey Player's song is over, and another app's needs system audio recording for its stems")
            stemsInPlayer = false
            dropStems()
        } else {
            stemsInPlayer = shifts && model.stemsEngaged && playerShiftable
        }
        syncPlayerStems()
        // The reminder of a refusal over another app's song doesn't belong on a song whose stems need no permission.
        if model.captureReminder == .stems, stemsAllowed { model.captureReminder = nil }
        // The permission came in the middle of the song, through another feature: the pitch change takes over.
        if handsOver, pitchWanted, !pitch.running { startPitch() }
    }

    /// The separation of Muskey Player's songs, and what Muskey Player says about the place of its song and its stems.
    private func connectStems() {
        filePlayer.onMove = { [weak self] in self?.playerMoved(to: $0) }
        filePlayer.keepsStems = { [weak self] in self?.keptStems != nil }
        filePlayer.onStemsFailed = { [weak self] _ in
            guard let self, stemsInPlayer else { return }
            stemsFailed("Muskey Player can't read them")
        }
        filePlayer.onClock = { [weak self] elapsed, at, rate in
            self?.stemsPlace.report(elapsed: elapsed, at: at, rate: rate)
            self?.nowPlaying.clock(elapsed: elapsed, at: at, rate: rate, bundleID: FilePlayer.bundleID)
            self?.playerRuns = rate > 0
        }
        stemsCache.live = { [separating = pitch.separatingLive] in separating.value }
        stemsCache.place = { [stemsPlace] in stemsPlace.now }
        stemsCache.onPart = { [weak self] in self?.syncPlayerStems() }
        stemsCache.onDone = { [weak self] path, ok in
            guard let self else { return }
            if !ok { stemsCacheFailed.insert(path) }
            stemsCacheLooked = nil
            syncStemsCache()
            if !ok, stemsInPlayer, path == filePlayer.current?.path { stemsFailed("the song couldn't be separated") }
            syncWaveformStems()
            if ok { fitShownLyrics() }
        }
    }

    /// While Muskey can't record the system's audio, Muskey Player plays the stems of its song itself, from the file that keeps
    /// them. They start as soon as the moment that plays is separated, with nothing to step back to, and a move of the song
    /// plays them at its new place at once.
    private var stemsInPlayer = false {
        didSet {
            guard stemsInPlayer != oldValue else { return }
            log(stemsInPlayer ? "stems: Muskey Player plays them itself, without system audio recording" : "stems: Muskey Player plays its song as it is")
            stemsWaitBegan = nil
            if !stemsInPlayer { partCache = nil }
            syncStemsPlace()
        }
    }

    /// Where Muskey Player is in the song, for the separation that starts there.
    private let stemsPlace = StemsPlace()

    private func syncStemsPlace() {
        stemsPlace.wanted = stemsInPlayer
        stemsPlace.start = stemsInPlayer && karaokeRestart == .waitingForModel
    }

    /// The stems that the file of the song has now: of the whole song, or of what is separated so far.
    private var playerStems: (cache: StemsCache, offset: Int, ready: [Range<Int>])? {
        guard let path = filePlayer.current?.path else { return nil }
        if let feed = pitch.stemsFeed, feed.path == path { return (feed.cache, feed.cache.dataOffset, [0 ..< feed.cache.frames]) }
        guard stemsCache.path == path, let part = stemsCache.part else { return nil }
        if partCache?.url != part.url { partCache = try? StemsCache(url: part.url) }
        return partCache.map { ($0, part.offset, part.ready) }
    }
    /// The file of a separation that still goes on, for its levels.
    private var partCache: StemsCache?

    /// Tells Muskey Player which stems to play, and how loud, or to play the song itself.
    private func syncPlayerStems() {
        guard stemsInPlayer, let path = filePlayer.openedPath, let (cache, offset, ready) = playerStems else { return filePlayer.setStems(nil) }
        let gains = cache.held.map { model.stemsMuted.contains($0) ? 0 : Float(model.stemVolumes[$0] ?? 1) }
        filePlayer.setStems(StemsRequest(path: path, file: cache.url.path, offset: offset, frames: cache.frames, rate: StemsCache.rate, scale: cache.scale,
                                         gains: gains, fade: pitch.stemsFade, ready: ready.map { [$0.lowerBound, $0.upperBound] }))
    }

    /// The stems of `seconds` of the song from `from` on are separated, or of what is left of it.
    private func playerStemsReady(from: Double, seconds: Double = 1) -> Bool {
        guard let (cache, _, ready) = playerStems else { return false }
        let first = min(cache.frames - 1, max(0, Int(from * StemsCache.rate))), last = min(cache.frames - 1, first + Int(seconds * StemsCache.rate))
        return ready.contains { $0.contains(first) && $0.contains(last) }
    }

    /// What the stems in Muskey Player wait for at the place that plays, or nil once they play.
    private func playerStemsProgress() -> StemsProgress? {
        let place = nowPlaying.track?.position(at: Date()) ?? 0
        guard !playerStemsReady(from: place) else {
            stemsWaitBegan = nil
            return nil
        }
        let began = stemsWaitBegan ?? Date()
        if stemsWaitBegan == nil {
            // A window of the song at the speed of this Mac, and a moment to start.
            playerStemsWait = max(1, StemModel.chunkSeconds / (StemsSpeed.learned?.speed ?? 4) + 0.5)
            stemsWaitBegan = began
        }
        guard StemModel.prepared else { return .loading }
        return .separating(min(0.97, Date().timeIntervalSince(began) / playerStemsWait))
    }
    private var stemsWaitBegan: Date?
    /// About the seconds that the first stems of a place take once the model is ready.
    private var playerStemsWait = 1.0

    /// How loud each stem is at the place that plays, on or off, as `ps_stems_level` gives it.
    private func playerStemLevels() -> [Float] {
        var levels = model.stemMeters.levels.map { $0 * 0.6 }
        guard model.playing, let place = nowPlaying.track?.position(at: Date()), playerStemsReady(from: place, seconds: 0.05), let (cache, _, _) = playerStems else { return levels }
        let count = Int(StemsCache.rate * 0.05), planes = cache.heldPlanes
        var samples = [Float](repeating: 0, count: count * planes.count)
        samples.withUnsafeMutableBufferPointer { cache.copy(planes, from: Int(place * StemsCache.rate), count: count, into: $0.baseAddress!) }
        for (i, stem) in cache.held.sorted(by: { $0.rawValue < $1.rawValue }).enumerated() where stem.rawValue < levels.count {
            let rms = vDSP.rootMeanSquare(samples[i * 2 * count ..< (i * 2 + 2) * count])
            levels[stem.rawValue] = max(rms, levels[stem.rawValue] + rms * 0.4)
        }
        return levels
    }

    /// A change that needs the pitch change was refused System Audio Recording. Muskey Player's song keeps its key
    /// change and tempo, which the player plays itself. Another app's song plays as it is, and the pill of what was
    /// changed shows the reminder.
    private func pitchRefused() {
        if playerShiftable, !pitchNeedsCapture { return syncPlayerPitch() }
        let wanted = slow.active ? slow.speed : nil
        let feature: CaptureFeature = model.stemsEngaged ? .stems : wanted != nil && model.shift == 0 ? .tempo : .pitch
        pitchFailed("system audio recording is not allowed")
        if feature == .tempo, let wanted {
            slowFailedPlayer = nowPlaying.player?.bundleID
            model.slowFailed = wanted
        }
        remindCapture(feature)
    }

    /// The reminder that the ✕ dismissed on Live system sound stays away while the sources show, until a listen is
    /// refused again.
    private var listenReminderDismissed = false
    private var captureWatch: Timer?

    /// Shows the reminder on the control of a feature that was refused, and reads the permission every 2 seconds for
    /// the next 5 minutes, so the features work once System Settings allows it.
    private func remindCapture(_ feature: CaptureFeature) {
        log("\(feature.rawValue) needs system audio recording, which is not allowed", .notice)
        if feature == .listen { listenReminderDismissed = false }
        model.captureReminder = feature
        watchCapture()
    }

    private func watchCapture() {
        captureWatch?.invalidate()
        let until = Date().addingTimeInterval(300)
        captureWatch = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, Date() < until else { return timer.invalidate() }
                guard AudioCapturePermission.granted else { return }
                timer.invalidate()
                self.captureAllowed()
            }
        }
    }

    /// System Settings allowed System Audio Recording: the reminders go, and the pitch change takes over from Muskey
    /// Player.
    private func captureAllowed() {
        log("system audio recording is allowed now", .notice)
        model.captureReminder = nil
        model.pitchFailed = false
        if model.slowFailed != nil { model.slowFailed = nil }
        if phoneListening { syncPhone() }
        syncPlayerPitch()
        if pitchWanted, !pitch.running { startPitch() }
    }

    /// Open System Settings on a reminder: the Screen & System Audio Recording pane, and the reminder goes.
    private func openCaptureSettings() {
        log("opening System Settings for system audio recording")
        dismissCaptureReminder()
        MainActor.assumeIsolated { PermissionsKit.openSettings(for: MuskeyPermissions.systemAudioRecording) }
        watchCapture()
    }

    /// A feature that hears other apps, used by a person: it runs with System Audio Recording, Muskey asks for it the
    /// first time, and a refusal turns the feature's control into the reminder.
    private func withCapture(_ feature: CaptureFeature, refused: @escaping () -> Void = {}, _ run: @escaping () -> Void) {
        switch AudioCapturePermission.status {
        case .granted: run()
        case .denied:
            refused()
            remindCapture(feature)
        case .undetermined:
            AudioCapturePermission.request { [self] granted in
                guard !granted else { return run() }
                refused()
                remindCapture(feature)
            }
        }
    }

    private func dismissCaptureReminder() {
        if model.captureReminder == .listen { listenReminderDismissed = true }
        if model.captureReminder == .tempo { model.slowFailed = nil }
        if model.captureReminder == .pitch { model.pitchFailed = false }
        model.captureReminder = nil
    }

    private func pitchFailed(_ reason: String) {
        log("pitch change failed: \(reason)", .error)
        slow.stop("the pitch change failed")
        pitch.stop()
        model.shift = 0
        model.relative = false
        pitch.semitones = 0
        model.stemVolumes = [:]
        pitch.stemVolumes = [:]
        model.stemsMuted = []
        pitch.mutedStems = []
        model.stemsEngaged = false
        pitch.stemsEngaged = false
        endKaraokeRestart()
        updateStemMeters(shown: model.shown)
        model.pitchFailed = true
        follow = nil
        keptKey = nil
        keptSpeed = nil
        keptStems = nil
        if filePlayer.speed != 1 { filePlayer.setSpeed(1) }
        pitch.correction = 0
        model.speed = 1
        syncPlayerPitch()
    }

    /// Stop Pitch Change in the HUD and in the menu: back to the original key, no key kept for the next songs,
    /// and the HUD closes.
    /// The ✕ on the stems: every stem plays again and the stems close into the Separate button. The stems of the whole
    /// song stay in the cache, so separating the song again is instant.
    private func closeStems() {
        log("stems closed")
        keptStems = nil
        dropStems()
    }

    /// Every stem plays again and the stems close, with Lock Instruments left as it is.
    private func dropStems() {
        model.stemsFailed = false
        model.stemVolumes = [:]
        pitch.stemVolumes = [:]
        model.stemsMuted = []
        pitch.mutedStems = []
        engageStems(false)
        refreshStatus()
    }

    /// ⌘⌫: the song as it was, at once: its key, its tempo and every stem, with Lock Key, Lock Tempo and Keep
    /// Instruments off. The HUD stays up.
    private func resetAll() {
        log("⌘⌫: the key, the tempo and the stems back to the original")
        keptSpeed = nil
        keptStems = nil
        if currentSpeed != 1 { playSpeed(1) }
        if !model.stemVolumes.isEmpty {
            model.stemVolumes = [:]
            pitch.stemVolumes = [:]
        }
        follow = nil
        model.pending = nil
        keptKey = nil
        model.stemsMuted = []
        pitch.mutedStems = []
        model.stemsEngaged = false
        pitch.stemsEngaged = false
        updateStemMeters(shown: model.shown)
        setShift(0, relative: false, byPerson: true)
        refreshStatus()
    }

    private func stopPitch() {
        follow = nil
        model.pending = nil
        keptKey = nil
        // The instruments play whole again, so the next songs don't get them back.
        keptStems = nil
        // The volumes set by a scroll go too, or the instruments would stay open at them over a song that plays whole.
        model.stemVolumes = [:]
        pitch.stemVolumes = [:]
        model.stemsMuted = []
        pitch.mutedStems = []
        model.stemsEngaged = false
        pitch.stemsEngaged = false
        endKaraokeRestart()
        updateStemMeters(shown: model.shown)
        setShift(0, relative: false, byPerson: false)
        if model.picking { dismiss() }
    }

    // MARK: Accurate separation

    /// The title of a song in Muskey Player, or its file's name. A file that plays without a title from a download has
    /// it in its tags, which Muskey Player reports through Now Playing.
    private func songName(_ path: String) -> String {
        if filePlayer.current?.path == path {
            if let title = filePlayer.current?.title, !title.isEmpty { return title }
            if let track = model.track, track.bundleID == FilePlayer.bundleID, let title = track.title, !title.isEmpty { return title }
        }
        return ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    /// Runs an alert in front of the other apps and above the HUD, which sits at the status bar's level. Without the
    /// forced activation, an alert opened while another app was in front stayed behind its windows.
    private func runInFront(_ alert: NSAlert) -> NSApplication.ModalResponse {
        let raised = NSApp.windows.filter { $0.isVisible && $0.level == .statusBar }
        raised.forEach { $0.level = .floating }
        NSApp.takeFocus()
        alert.window.level = .modalPanel
        dialogOpen = true
        defer {
            dialogOpen = false
            raised.forEach { $0.level = .statusBar }
            // The app that was in front gets the keyboard back, as after the save panel.
            if !NSApp.windows.contains(where: { $0.isVisible && $0.styleMask.contains(.titled) && $0 != alert.window }),
               let lastOtherApp, lastOtherApp != .current { frontAfterClose(lastOtherApp) }
        }
        return alert.runModal()
    }

    /// The accurate stems that the HUD shows: the ones that play for at least 4 seconds within 20 dB of the song. The
    /// model leaves a little of the others in every stem, which stays further under the song than that.
    static func audibleStems(_ cache: StemsCache) -> [Stem] {
        Stem.accurate.filter { cache.held.contains($0) && (cache.audible[$0] ?? 0) >= 4 }
    }

    /// The HUD shows the stems of the accurate separation while the song in Muskey Player plays from them.
    private func syncAccurateStems() {
        let shown = pitch.stemsFeed.flatMap { $0.cache.accurate ? Self.audibleStems($0.cache) : nil }
        guard shown != Stem.playingAccurate else { return }
        Stem.playingAccurate = shown
        // Stems that the other list doesn't have play again, so none stays muted out of sight.
        model.stemsMuted = model.stemsMuted.filter { Stem.shown.contains($0) }
        model.stemsLayout += 1
        log("stems: \(shown.map { "\($0.count) accurate stems: \($0.map(\.name).joined(separator: ", "))" } ?? "the live stems")")
        refreshStatus()
    }

    /// Run More Accurate Stem Separation for the song in Muskey Player, or Stop while it runs or is paused.
    private func toggleAccurate() {
        if accurate.running || accurate.paused { return accurate.cancel() }
        guard let path = filePlayer.current?.path else { return }
        startAccurate(path)
    }

    /// Asks first every time, with the time that the whole song takes on this Mac.
    private func startAccurate(_ path: String) {
        guard AccurateModel.installed else { return askForAccurateModel(path) }
        let name = songName(path)
        let alert = NSAlert()
        alert.messageText = "Run more accurate stem separation on \(quotedName(name))?"
        let seconds = (try? AVAudioFile(forReading: URL(fileURLWithPath: path))).map { Double($0.length) / $0.fileFormat.sampleRate }
        let estimate = seconds.map { "It will take about \(AccurateSeparation.describe(AccurateSeparation.estimate(seconds: $0))) to separate the whole song. " } ?? ""
        alert.informativeText = estimate + "The separation keeps going after Muskey quits."
        alert.addButton(withTitle: "Separate")
        alert.addButton(withTitle: "Cancel")
        guard runInFront(alert) == .alertFirstButtonReturn else { return }
        accurateActivity = .separating(name: name, progress: 0, left: nil)
        accurate.start(path, name: name)
        refreshStatus()
    }

    /// The model isn't installed: the question names its size, and the separation starts once it is downloaded.
    private func askForAccurateModel(_ path: String) {
        let download = ModelDownload.accurate
        let alert = NSAlert()
        alert.messageText = "Download the accurate separation model (\(download.size / 1_000_000) MB)?"
        alert.addButton(withTitle: "Download")
        alert.addButton(withTitle: "Cancel")
        guard runInFront(alert) == .alertFirstButtonReturn else { return }
        accurateWaiting = path
        MainActor.assumeIsolated {
            download.onInstalled = { [weak self] in
                guard let self, let path = accurateWaiting else { return }
                accurateWaiting = nil
                startAccurate(path)
            }
            download.start()
        }
    }

    /// What the menu bar item offers for the accurate separation of the song in Muskey Player.
    private var accurateMenu: AccurateMenu {
        if accurate.running, let job = accurate.job {
            let left = accurate.secondsLeft.map { " · \(AccurateSeparation.describe($0)) left" } ?? ""
            return .running("\(job.name) · \(Int((accurate.fraction * 100).rounded(.down)))%\(left)")
        }
        if accurate.paused, let job = accurate.job {
            return .paused("\(job.name) · Paused at \(Int((accurate.fraction * 100).rounded(.down)))%")
        }
        guard AccurateModel.supported, let path = filePlayer.current?.path, filePlayer.hasSong else { return .hidden }
        return pitch.stemsFeed?.path == path && pitch.stemsFeed?.cache.accurate == true ? .hidden : .available
    }

    private func refreshStatus() {
        if mini.key != currentKey { mini.key = currentKey }
        syncQueueRow()
        fitChords()
        syncSavable()
        syncPauseStop()
        statusItem.accurate = accurateMenu
        statusItem.update(shift: model.shift, from: shiftBase, heard: shiftBase.map { model.shown($0.transposed(by: model.shift)) }, kept: keptKey,
                          keptTempo: keptSpeed != nil, keptInstruments: keptStems != nil, current: currentKey,
                          stems: model.stemsAdjusted ? Stem.shown.filter { !model.stemsMuted.contains($0) } : nil,
                          alwaysShown: prefs.menuBarIcon == .always, playing: filePlayer.hasSong, savable: model.savable, miniPlayer: prefs.miniPlayer,
                          hotkey: prefs.hotkey, micHotkey: prefs.micHotkey, cabinetHotkey: prefs.cabinetHotkey, jumpHotkey: prefs.jumpHotkey,
                          recording: model.mic?.status)
    }

    private func logShift() {
        guard let base = shiftBase else { return }
        let shift = model.shift
        let gaps = pitch.running || pitch.gaps == 0 ? "" : ", \(pitch.gaps) gaps in the output"
        // With stems muted, the pitch change keeps running in the original key.
        if shift == 0, pitch.running, model.stemsEngaged { return log("original key, stems playing apart") }
        if shift == 0, pitch.running, lyricsDelayed { return log("original key, 30 seconds behind for the lyrics") }
        if shift == 0, pitch.running, pitch.correction != 0 {
            return log(String(format: "original key, corrected by %+.2f semitones for the tempo", pitch.correction))
        }
        log(shift == 0 ? "pitch change stopped\(gaps)" : "pitch change \(Shift.text(shift)): \(base.name) to \(model.shown(base.transposed(by: shift)).name)", .notice)
    }

    /// Cancels a listen in progress, or closes the result or the key picker. A pitch change keeps running.
    // MARK: Recording from the microphone

    private var micRecorder: MicRecorder?
    private var micHotKey: HotKey?
    /// The status that the menu bar shows, which it redraws only when this changes.
    private var micStatus: String?
    /// The recording from the microphone that Muskey Player plays.
    private var recordingPath: String?
    private var recordingRedetect: DispatchWorkItem?
    private var recoveredURL: URL?

    private var linkHotKey: HotKey?
    private var cabinetHotKey: HotKey?
    private var jumpHotKey: HotKey?

    /// Settings > General > Jump to hotkey, which opens Jump to from any app and closes it.
    private func registerJumpHotKey(_ shortcut: Shortcut?) {
        jumpHotKey = nil
        prefs.jumpHotkeyFailed = false
        guard let shortcut else { return }
        do {
            jumpHotKey = try HotKey(keyCode: shortcut.keyCode, modifiers: shortcut.modifiers) { [weak self] in self?.toggleJump() }
        } catch {
            prefs.jumpHotkeyFailed = true
            log("\(error); is \(shortcut.symbols) taken by another app?", .error)
        }
    }

    /// Settings > General > Vinyl cabinet hotkey, which opens the vinyl cabinet from any app and closes it.
    private func registerCabinetHotKey(_ shortcut: Shortcut?) {
        cabinetHotKey = nil
        prefs.cabinetHotkeyFailed = false
        guard let shortcut else { return }
        do {
            cabinetHotKey = try HotKey(keyCode: shortcut.keyCode, modifiers: shortcut.modifiers) { [weak self] in self?.toggleCabinet() }
        } catch {
            prefs.cabinetHotkeyFailed = true
            log("\(error); is \(shortcut.symbols) taken by another app?", .error)
        }
    }

    /// Settings > General > Download music from copied URL, which downloads the copied link into the library.
    private func registerLinkHotKey(_ shortcut: Shortcut?) {
        linkHotKey = nil
        prefs.linkHotkeyFailed = false
        guard let shortcut else { return }
        do {
            linkHotKey = try HotKey(keyCode: shortcut.keyCode, modifiers: shortcut.modifiers) { [weak self] in
                self?.log("link hotkey", .debug)
                MainActor.assumeIsolated { _ = LinkAdder.shared.addCopied() }
            }
        } catch {
            prefs.linkHotkeyFailed = true
            log("\(error); is \(shortcut.symbols) taken by another app?", .error)
        }
    }

    private func registerMicHotKey(_ shortcut: Shortcut?) {
        micHotKey = nil
        prefs.micHotkeyFailed = false
        guard let shortcut else { return }
        do {
            micHotKey = try HotKey(keyCode: shortcut.keyCode, modifiers: shortcut.modifiers) { [weak self] in self?.toggleMic() }
        } catch {
            prefs.micHotkeyFailed = true
            log("\(error); is \(shortcut.symbols) taken by another app?", .error)
        }
    }

    /// The microphone hotkey, Microphone in Nothing playing and the menu: starts a recording, or stops the one that runs.
    private func toggleMic() {
        if micRecorder != nil { return stopMic() }
        if Self.stringOption("--mic-file") != nil { return startMic() }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: startMic()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                DispatchQueue.main.async {
                    if granted { self?.startMic() } else { self?.log("microphone: recording was not allowed", .error) }
                }
            }
        default:
            log("microphone: recording is not allowed in Privacy & Security", .error)
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") { NSWorkspace.shared.open(url) }
        }
    }

    /// A recording started from the phone with Settings > Remote > Hide HUD for phone actions on, which records with the
    /// HUD hidden until someone at the Mac asks for it.
    private var micHeadless = false

    /// Starts recording from the Mac's microphone, or from a phone's when `phone` gives its rate and name. `headless`
    /// keeps the HUD hidden, for a recording that a phone started while the HUD was closed.
    private func startMic(phone: (rate: Double, name: String)? = nil, headless: Bool = false) {
        guard micRecorder == nil else { return }
        let source: MicRecorder.Source = if let phone {
            .phone(rate: phone.rate, name: phone.name)
        } else if let file = Self.stringOption("--mic-file") {
            .file(file, speed: Self.stringOption("--mic-speed").flatMap(Double.init) ?? 1)
        } else {
            .microphone(uid: Self.stringOption("--mic-device") ?? prefs.micDevice, name: prefs.micDeviceName.isEmpty ? nil : prefs.micDeviceName)
        }
        let recorder = MicRecorder(source: source, sensitivity: prefs.micSensitivity)
        recorder.onUpdate = { [weak self] analysis, seconds in
            guard let self, micRecorder === recorder, model.mic != nil, model.mic?.finishing != true else { return }
            model.mic?.analysis = analysis
            model.mic?.seconds = seconds
            if model.mic?.status != micStatus {
                micStatus = model.mic?.status
                refreshStatus()
            }
        }
        recorder.onLevel = { [weak self] level, seconds in
            guard let self, micRecorder === recorder else { return }
            model.micMeter.take(level: level, seconds: seconds)
        }
        recorder.onKey = { [weak self] result, peak in
            guard let self, micRecorder === recorder, peak >= 0.0005, let key = DetectedKey(result) else { return }
            model.mic?.key = key
        }
        recorder.onDevice = { [weak self] name, lost in
            guard let self, micRecorder === recorder else { return }
            model.mic?.device = name
            model.mic?.tried = lost
        }
        recorder.onStall = { [weak self] reason in
            guard let self, micRecorder === recorder else { return }
            log("microphone: \(reason), stopping and keeping the recording", .error)
            stopMic()
        }
        // Set before the HUD that shows closes, so its close starts no automatic listen.
        micRecorder = recorder
        recordingRedetect?.cancel()
        if recorder.fromPhone { WebRemote.phoneRecorder.withLock { $0 = recorder } }
        if headless, state == .idle || panel.headless {
            if !panel.headless { log("the HUD runs hidden for the phone") }
            panel.headless = true
            micHeadless = true
        } else if !headless, panel.headless {
            // Started at the Mac while a phone's request ran with the HUD hidden: the recording shows.
            panel.headless = false
            log("the HUD that ran hidden for the phone shows for the recording")
        }
        if state != .idle { dismiss() }
        // A song from Muskey Player, like the last recording, would be recorded too.
        if playsInFilePlayer, nowPlaying.track?.playing == true {
            log("microphone: pausing Muskey Player while it records")
            filePlayer.pause()
        }
        model.micMeter.reset()
        var started = RecordingAnalysis(rate: 48000)
        started.sensitivity = prefs.micSensitivity
        model.mic = MicState(analysis: started, hotkey: prefs.micHotkey?.symbols ?? "", phone: recorder.fromPhone)
        recorder.start { [weak self] error in
            guard let self, micRecorder === recorder else { return }
            if let error {
                model.mic?.failed = true
                return log("microphone: \(error.localizedDescription)", .error)
            }
            if let fallback = recorder.fallback {
                log("microphone: \(fallback.tried) is unavailable, recording from \(fallback.using)", .error)
            }
            log("microphone: recording from \(recorder.deviceName) to \(recorder.base)")
            model.mic?.device = recorder.deviceName
            model.mic?.tried = recorder.fallback?.tried
        }
        showMic()
        refreshStatus()
    }

    private func showMic() {
        guard model.mic != nil else { return }
        session += 1
        state = .showing
        stayOpen = true
        model.shown = true
        panel.setInteraction(clickable: true, keyboard: false)
        panel.present()
    }

    /// The recorder is gone: the HUD, the menu bar and the phone stop showing it.
    private func endMic() {
        if let recorder = micRecorder, recorder.fromPhone {
            WebRemote.phoneRecorder.withLock { if $0 === recorder { $0 = nil } }
            WebRemote.phoneToken.withLock { $0 = nil }
        }
        micRecorder = nil
        micStatus = nil
        model.mic = nil
        refreshStatus()
    }

    /// A recording that ran with the HUD hidden ended without a song to play: the hidden HUD closes.
    private func endHeadlessMic() {
        guard micHeadless else { return }
        micHeadless = false
        if headlessJobs == 0 { panel.headless = false }
    }

    /// Stops the recording and plays it in Muskey Player once its song file is written.
    private func stopMic() {
        guard let recorder = micRecorder, model.mic?.finishing != true else { return }
        model.mic?.finishing = true
        log("microphone: stopping")
        let failed = model.mic?.failed == true
        recorder.stop { [weak self] url, analysis in
            guard let self, micRecorder === recorder else { return }
            endMic()
            if !failed { prefs.micSensitivity = analysis.sensitivity }
            guard let url else {
                if analysis.duration > 0 {
                    log("microphone: the recording couldn't be written as a song file; its samples stay for Retry and the next launch", .error)
                    saveActivity = .recordingFailed(name: recorder.base)
                }
                dismiss()
                return endHeadlessMic()
            }
            log(String(format: "microphone: %.1f s in %@, %d parts of music", analysis.duration, url.lastPathComponent, analysis.regions().count))
            // Hearing a recording back right after it stops isn't a play of it, so it stays New in the library.
            MainActor.assumeIsolated {
                RecordingPlays.justRecorded = url.path
                NotificationCenter.default.post(name: RecordingShelf.changed, object: nil)
            }
            if micHeadless {
                // Played like a song sent from the phone, which keeps the HUD hidden until it plays.
                micHeadless = false
                MainActor.assumeIsolated { _ = CLIService.shared.handle(CLIRequest(command: .play, inputs: [url.path], headless: true)) }
            } else {
                open([url])
            }
        }
    }

    /// Space over the recording HUD, Pause and Resume: while paused, the microphone runs and nothing that it hears is
    /// kept, and the recording goes on from where it paused.
    private func pauseMic(_ on: Bool) {
        guard let recorder = micRecorder, let mic = model.mic, !mic.finishing, !mic.failed, mic.paused != on else { return }
        model.mic?.paused = on
        recorder.setPaused(on)
        if on { model.micMeter.rest() }
        log(String(format: "microphone: %@ at %.1f s", on ? "paused" : "resumed", model.micMeter.seconds))
        micStatus = model.mic?.status
        refreshStatus()
    }

    /// Cancel: the recording stops and its files are deleted.
    private func cancelMic() {
        guard let recorder = micRecorder, model.mic?.finishing != true else { return }
        model.mic?.finishing = true
        log("microphone: cancelled, deleting \(recorder.base)")
        recorder.cancel { [weak self] in
            guard let self, micRecorder === recorder else { return }
            endMic()
            dismiss()
            endHeadlessMic()
        }
    }

    private func editMic(_ analysis: RecordingAnalysis) {
        guard let recorder = micRecorder else { return }
        model.mic?.analysis = analysis
        prefs.micSensitivity = analysis.sensitivity
        recorder.setSensitivity(analysis.sensitivity)
        recorder.setEdits(analysis.edits)
    }

    /// Muskey Player plays a recording from the microphone, whose parts show under the waveform.
    private func syncRecording() {
        let path = filePlayer.current?.path
        guard path != recordingPath else { return }
        recordingPath = path
        // Recordings are marked New in the library until Muskey Player plays them.
        if let path { MainActor.assumeIsolated { RecordingPlays.opened(path) } }
        model.recording = path.flatMap(RecordingStore.analysis(forSong:))
        if model.recording != nil, let path { RecordingStore.touch(forSong: path) }
        model.recordingHeard.ranges = []
        recordingSkip?.invalidate()
        recordingSkip = nil
        guard model.recording != nil else { return }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in self?.skipOutsideMusic() }
        RunLoop.main.add(timer, forMode: .common)
        recordingSkip = timer
    }

    private var recordingSkip: Timer?
    /// Where the song was at the last check, to tell a jump that a click or a key made from the song playing on.
    private var lastSkipCheck: (position: Double, at: Date)?
    /// A part that isn't music, which a click on the waveform or a seek moved the song into: it plays to its end.
    private var auditioning: ClosedRange<Double>?
    /// Muskey's own move, which isn't a jump of the person's.
    private var skipMoveAt = Date.distantPast

    /// A recording plays its highlighted parts in a loop: from a part that isn't used for the key, the song moves to
    /// the next one that is, and after the last one back to the first. A loop of the whole song does the same, and a
    /// region loop skips the parts in it that aren't music. A part that the person moved the song into plays.
    private func skipOutsideMusic() {
        notePosition(nowPlaying.track)
        guard micRecorder == nil, let recording = model.recording, playsInFilePlayer, let track = nowPlaying.track, track.playing, model.seekable,
              let now = track.position(at: Date()) else { return lastSkipCheck = nil }
        // A move of the person's that the player hasn't reported yet: the song is still where it was before it.
        if let target = seekTarget, Date().timeIntervalSince(target.at) < 1, Date().timeIntervalSince(skipMoveAt) > 1.5,
           abs(now - target.seconds) > 0.6 { return lastSkipCheck = nil }
        let last = lastSkipCheck
        lastSkipCheck = (now, Date())
        // A jump that Muskey didn't make: the person moved the song, and the waveform turns honey from there on.
        let jumped = last.map { Date().timeIntervalSince(skipMoveAt) > 1.5 && abs(now - ($0.position + Date().timeIntervalSince($0.at))) > 0.6 } ?? false
        // After a pause, the song goes on from where it stopped, unless it was moved while paused.
        let resumed = last == nil && (model.recordingHeard.ranges.last.map { abs(now - $0.upperBound) < 0.5 } ?? false)
        if jumped || (last == nil && !resumed) { model.recordingHeard.reset(at: now) } else { model.recordingHeard.extend(to: now) }
        var regions = recording.regions()
        // A region loop keeps to the music inside it, and plays as it is when it holds none.
        if let loop = model.loop, let end = loop.end {
            regions = regions.compactMap { region in
                let start = max(region.lowerBound, loop.start), stop = min(region.upperBound, end)
                return start < stop ? start ... stop : nil
            }
        }
        guard let first = regions.first else { return }
        // Music that runs to the end of the file goes back a little before it, before the player stops or moves on.
        let ending = regions.last.map { $0.upperBound >= (track.duration ?? .infinity) - 0.3 && now >= $0.upperBound - 0.25 } ?? false
        let inside = !ending && regions.contains { $0.lowerBound - 0.05 <= now && now < $0.upperBound }
        if inside { return auditioning = nil }
        // The person moved the song into this part to hear it.
        if jumped, recording.leftOut(at: now) != auditioning {
            auditioning = recording.leftOut(at: now)
            if let auditioning { log(String(format: "recording: playing the part from %.1f to %.1f s that isn't used for the key", auditioning.lowerBound, auditioning.upperBound)) }
        }
        if let auditioning, auditioning.lowerBound - 0.1 <= now, now < auditioning.upperBound { return }
        auditioning = nil
        // A seek that the player hasn't reported yet.
        if let target = seekTarget, Date().timeIntervalSince(target.at) < 1 { return }
        let next = regions.first { $0.lowerBound > now } ?? first
        seekTarget = (track.song, next.lowerBound, Date())
        skipMoveAt = Date()
        let back = next == first && now > first.upperBound
        log(String(format: "recording: %@ the music at %.1f s", back ? "back to" : "skipping to", next.lowerBound))
        // Going back to the first part starts the honey over; a skip forward leaves the skipped part grey.
        if back { model.recordingHeard.reset(at: next.lowerBound) } else { model.recordingHeard.start(at: next.lowerBound) }
        moveSong(track, to: next.lowerBound)
    }

    /// A part of the recording that plays was added to the key or left out, or a sensitivity changed: the key is read
    /// again from the parts used for it, a moment after the last change.
    private func editRecording(_ analysis: RecordingAnalysis) {
        guard let path = recordingPath else { return }
        model.recording = analysis
        RecordingStore.save(analysis, forSong: path)
        prefs.micSensitivity = analysis.sensitivity
        recordingRedetect?.cancel()
        // Read only while the HUD shows the recording: a closed HUD would open again for the listen.
        let work = DispatchWorkItem { [weak self] in
            guard let self, state != .idle, micRecorder == nil, recordingPath != nil else { return }
            redetect()
        }
        recordingRedetect = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }

    /// Recordings that a crash or a forced quit cut short become song files, and the pill at the top right plays the
    /// newest one.
    private func recoverRecordings() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let urls = RecordingStore.recover()
            guard let newest = urls.max(by: { $0.lastPathComponent < $1.lastPathComponent }) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                log("microphone: recovered \(urls.map(\.lastPathComponent).joined(separator: ", "))", .notice)
                NotificationCenter.default.post(name: RecordingShelf.changed, object: nil)
                recoveredURL = newest
                saveActivity = .recovered(name: newest.deletingPathExtension().lastPathComponent)
            }
        }
    }

    /// Escape, Return and the ✕ close the HUD. A recording from the microphone that Muskey Player plays is closed with
    /// it: left in Muskey Player, it kept looping its music out of sight, and the hotkey read it again in place of the
    /// Mac's sound, so Nothing playing and its buttons never came back. It stays in Recents and on disk.
    private func closeHUD() {
        let recording = model.recording != nil && model.mic == nil && micRecorder == nil && recordingPath != nil && filePlayer.current?.path == recordingPath
        dismiss()
        guard recording else { return }
        log("recording: closed with the HUD")
        filePlayer.close()
    }

    private func dismiss() {
        // A song that opened and failed, or a HUD closed while its song opened, leaves no listen for a later song.
        openedByPerson = false
        stopCapture()
        analyzer = nil
        follow = nil
        stayOpen = false
        redetecting = false
        model.pending = nil
        if model.picking {
            if !panel.headless, NSApp.isActive, let lastOtherApp, lastOtherApp != .current { lastOtherApp.activate() }
            if pitchWanted {
                logShift()
            } else if pitch.running {
                pitch.stopSmoothly { [self] in logShift() }
            }
        }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        model.picking = false
        model.hovering = false
        model.moved = nil
        model.shortcuts = false
        model.openingGlass = nil
        model.lyricsShown = false
        model.lyricsFocus = false
        lyricsSong = nil
        lyricsSync.end()
        updateLyricsClock(shown: model.shown)
        // The HUD fades out with Albums still in it, and lets the clicks through while it does.
        panel.albumsOpen = false
        panel.setInteraction(clickable: false, keyboard: false)
        session += 1
        state = .idle
        raisedForOpening = false
        let current = session
        panel.fadeOut { [self] in
            guard session == current else { return }
            // Hidden first: the library becomes key again as the HUD goes, and a HUD that still counted as shown went
            // back into it, which left its room empty along the library's bottom.
            model.shown = false
            // The library gives up the room that the HUD had along its bottom.
            hudLeftLibrary()
            panel.orderOut(nil)
            model.overRecord = false
            model.wave.clearEnd()
        }
        autoListenIfNeeded()
    }

    /// Logs every time the main thread stops answering for half a second or more.
    private let hangWatch = HangWatch()

    /// The app delegate's lines go through here rather than straight to `appLog`, so that a line built from many parts
    /// stays one call, and so that `--log-keys` can add the host time to each of them.
    private func log(_ line: String, _ level: OSLogType = .info) {
        // With `--log-keys`, each line also gets the host time in seconds, to line up a recording with the keys.
        let host = Self.logKeys ? String(format: "  @%.3f", CACurrentMediaTime()) : ""
        appLog.log(level: level, "\(line, privacy: .public)\(host, privacy: .public)")
    }
}

extension EnvironmentValues {
    @Entry var renderingPreview = false
    /// How opaque the flat stand-in for the HUD's glass is in renders: see-through in the pictures of Settings > HUD,
    /// which draw a blurred wallpaper under it.
    @Entry var glassStandIn: Double = 1
    /// The region loop of the song, for the time bar and the lyrics.
    @Entry var songLoop: LoopRegion?
    @Entry var songChords: SongChords?
    /// The Chords pill and the capo in the row of the lyrics' service, for a song whose chords were found.
    @Entry var chordsControls: ChordsControls?
    /// The Fix timing pill over lyrics with times, nil when no fit can run for the song.
    @Entry var lyricsTiming: LyricsTimingPill?
}

/// `--render <dir>` writes a PNG of each HUD state over a light and a dark backdrop, to check the design without the screen.
/// The mini player on each side of its record, with pills on the rim, as a plain vinyl, and the editor of Settings.
@MainActor func renderMiniPreviews(to dir: String) {
    let model = HUDSample.model(card: false, relative: false)
    model.tempo = SongTempo(song: nil, bpm: 124)
    model.queue = HUDSample.queue
    model.queueCurrent = model.queue[1].id
    func makeBackground(_ material: MiniMaterial, roundness: Double = 1, tint: (Double, Double, Double, Double)? = nil) -> MiniBackground {
        var background = MiniBackground()
        background.material = material
        background.roundness = roundness
        if let tint {
            background.tinted = true
            (background.red, background.green, background.blue, background.opacity) = tint
        }
        return background
    }
    let plain = MiniLayout(line: [], track: false, artist: false, album: false)
    let teal = (0.2, 0.49, 0.49, 0.55)
    let ember = (0.36, 0.09, 0.15, 0.4)
    // Every variant sets its background, so none of them shows the one saved in Settings.
    let variants: [(String, MiniTextSide, MiniLayout, MiniBackground)] = [
        ("below", .below, MiniLayout(), MiniBackground()),
        ("above", .above, MiniLayout(), MiniBackground()),
        ("right", .right, MiniLayout(), MiniBackground()),
        ("left", .left, MiniLayout(), MiniBackground()),
        ("pills", .below, MiniLayout(top: .key, bottom: .tempo, line: [.next]), MiniBackground()),
        ("plain", .below, plain, MiniBackground()),
        ("tempo-only", .below, MiniLayout(bottom: .tempo, line: [], track: false, artist: false, album: false), MiniBackground()),
        ("left-long", .left, MiniLayout(), MiniBackground()),
        ("right-long", .right, MiniLayout(line: [.key, .tempo, .timeLeft]), MiniBackground()),
        ("left-short", .left, MiniLayout(), MiniBackground()),
        ("below-long", .below, MiniLayout(), MiniBackground()),
        ("bg-glass-below", .below, MiniLayout(), makeBackground(.glass)),
        ("bg-glass-below-long", .below, MiniLayout(), makeBackground(.glass)),
        ("bg-glass-above-long", .above, MiniLayout(), makeBackground(.glass, tint: ember)),
        ("bg-thick-right", .right, MiniLayout(), makeBackground(.thick)),
        ("bg-thin-right-long", .right, MiniLayout(line: [.key, .tempo, .timeLeft]), makeBackground(.thin, roundness: 0.5)),
        ("bg-colour-left-short", .left, MiniLayout(), makeBackground(.colour, roundness: 0, tint: teal)),
        ("bg-thick-left-short", .left, MiniLayout(line: [.key, .tempo, .timeLeft]), makeBackground(.ultraThick)),
        ("bg-colour-left-long", .left, MiniLayout(), makeBackground(.colour, roundness: 0, tint: teal)),
        ("bg-clear-pills", .below, MiniLayout(top: .key, bottom: .tempo, line: [.next]), makeBackground(.clearGlass, roundness: 0.35, tint: ember)),
        ("bg-plain-circle", .below, plain, makeBackground(.glass)),
        ("bg-glass-pills", .below, MiniLayout(top: .key, bottom: .tempo, line: [.next]), makeBackground(.glass)),
        ("bg-glass-plain-pills", .below, MiniLayout(top: .key, bottom: .tempo, line: [], track: false, artist: false, album: false), makeBackground(.glass)),
        ("bg-plain-square", .below, MiniLayout(bottom: .tempo, line: [], track: false, artist: false, album: false), makeBackground(.colour, roundness: 0.25, tint: teal)),
        ("bg-mint-below", .below, MiniLayout(line: [.key, .speed, .timeLeft]), makeBackground(.colour, roundness: 0.35, tint: (0.9, 1, 0.93, 1))),
        ("bg-yellow-right", .right, MiniLayout(), makeBackground(.thick, roundness: 0.6, tint: (1, 0.85, 0.3, 0.85))),
    ]
    for (name, side, layout, background) in variants {
        let sample = HUDSample.track
        model.track = name.hasSuffix("-long")
            ? NowPlaying.Track(title: "Paper Lanterns (feat. Someone With a Long Name and Another One)", artist: sample.artist, album: sample.album,
                               duration: sample.duration, elapsed: sample.elapsed, timestamp: sample.timestamp, rate: 0, bundleID: nil)
            : name.hasSuffix("-short")
            ? NowPlaying.Track(title: "Tide", artist: "Mira Vale", album: "Low Tide Radio",
                               duration: sample.duration, elapsed: sample.elapsed, timestamp: sample.timestamp, rate: 0, bundleID: nil)
            : sample
        let mini = MiniState()
        mini.key = DetectedKey(pitchClass: 1, minor: true)
        mini.side = side
        mini.layout = layout
        mini.background = background
        mini.songOnRecord = false
        let view = MiniPlayerView(model: model, mini: mini)
            .background(LinearGradient(colors: [Color(red: 0.36, green: 0.42, blue: 0.5), Color(red: 0.62, green: 0.55, blue: 0.5)], startPoint: .top, endPoint: .bottom))
            .environment(\.renderingPreview, true)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        if let image = renderer.nsImage, let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: dir).appending(path: "mini-\(name).png"))
            renderBreathe()
        }
    }
    // The song on the record: three, two and one lines, long lines (a title of 72 characters), the smallest and the
    // largest record, a light cover, and pills beside the record, each over a light and a dark wallpaper.
    let darkCover = model.artwork
    let lightCover = NSImage(size: NSSize(width: 300, height: 300), flipped: false) { rect in
        NSGradient(colors: [NSColor(white: 0.99, alpha: 1), NSColor(calibratedRed: 1, green: 0.93, blue: 0.74, alpha: 1)])?.draw(in: rect, angle: 90)
        NSColor(calibratedRed: 0.97, green: 0.83, blue: 0.52, alpha: 1).setFill()
        NSBezierPath(ovalIn: NSRect(x: 160, y: 170, width: 90, height: 90)).fill()
        return true
    }
    let noAlbum = MiniLayout(line: [], track: true, artist: true, album: false)
    let titleOnly = MiniLayout(line: [], track: true, artist: false, album: false)
    let full = MiniLayout(line: [])
    let records: [(String, MiniLayout, Double, Bool, NSImage?)] = [
        ("record-3", full, 1, false, darkCover), ("record-2", noAlbum, 1, false, darkCover), ("record-1", titleOnly, 1, false, darkCover),
        ("record-long", full, 1, true, darkCover), ("record-1-long", titleOnly, 1, true, darkCover),
        ("record-small", full, MiniPlayerView.scales.lowerBound, false, darkCover), ("record-small-long", full, MiniPlayerView.scales.lowerBound, true, darkCover),
        ("record-large", full, MiniPlayerView.scales.upperBound, false, darkCover), ("record-large-long", full, MiniPlayerView.scales.upperBound, true, darkCover),
        ("record-light-cover", full, 1, false, lightCover), ("record-light-cover-long", full, 1, true, lightCover),
        ("record-pills", MiniLayout(line: [.key, .tempo, .timeLeft]), 1, false, darkCover),
        // A single pill hangs from the record's edge; two pills, or one in the line and one on the rim, stay under it.
        ("record-hang", MiniLayout(line: [.key]), 1, false, darkCover), ("record-hang-bg", MiniLayout(line: [.key]), 1, false, darkCover),
        ("record-hang-small", MiniLayout(line: [.key]), MiniPlayerView.scales.lowerBound, false, darkCover),
        ("record-hang-large", MiniLayout(line: [.key]), MiniPlayerView.scales.upperBound, false, darkCover),
        ("record-two-small", MiniLayout(line: [.key, .tempo]), MiniPlayerView.scales.lowerBound, false, darkCover),
        ("record-two-large", MiniLayout(line: [.key, .tempo]), MiniPlayerView.scales.upperBound, false, darkCover),
        ("record-rim-line", MiniLayout(bottom: .tempo, line: [.key]), 1, false, darkCover),
        ("record-hang-round", MiniLayout(line: [.key]), MiniPlayerView.scales.lowerBound, false, darkCover),
        ("record-hang-next", MiniLayout(line: [.next]), MiniPlayerView.scales.lowerBound, false, darkCover),
        ("record-hang-next-round", MiniLayout(line: [.next]), MiniPlayerView.scales.lowerBound, false, darkCover),
        // The pointer over the record: the lines make way for the buttons.
        ("record-hover", full, 1, false, darkCover),
    ]
    for (name, layout, scale, long, cover) in records {
        let sample = HUDSample.track
        model.track = long
            ? NowPlaying.Track(title: "Paper Lanterns Over the Harbour (Extended Version, Live at Harbour Hall)", artist: "Mira Vale and the Low Tide Orchestra",
                               album: "Low Tide Radio: The Complete Harbour Sessions", duration: sample.duration, elapsed: sample.elapsed,
                               timestamp: sample.timestamp, rate: 0, bundleID: nil)
            : sample
        model.artwork = cover
        MiniPlayerView.renderScale = scale
        for (scheme, wallpaper) in [("light", Color(white: 0.86)), ("dark", Color(white: 0.12))] {
            let mini = MiniState()
            mini.key = DetectedKey(pitchClass: 1, minor: true)
            mini.side = .below
            mini.layout = layout
            mini.songOnRecord = true
            if name.hasSuffix("-bg") { mini.background = makeBackground(.glass, roundness: 0.6, tint: ember) }
            if name.hasSuffix("-round") { mini.background = makeBackground(.colour, roundness: 1, tint: teal) }
            let view = MiniPlayerView(model: model, mini: mini)
                .background(wallpaper)
                .environment(\.renderingPreview, true)
                .environment(\.recordHovered, name == "record-hover")
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            if let image = renderer.nsImage, let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: dir).appending(path: "mini-\(name)-\(scheme).png"))
                renderBreathe()
            }
        }
    }
    MiniPlayerView.renderScale = nil
    model.artwork = darkCover
    model.track = HUDSample.track
    // Settings > Mini player > Record, in both schemes.
    for scheme in [ColorScheme.light, .dark] {
        let form = Form {
            Section("Record") { MiniRecordSizeRow(scale: .constant(1.25)) }
        }
        .formStyle(.grouped)
        renderOffscreen(form, size: CGSize(width: 520, height: 110), scheme: scheme,
                        to: URL(fileURLWithPath: dir).appending(path: "mini-record-size-\(scheme == .dark ? "dark" : "light").png"))
    }
    // The editor once more with the song on the record, where only the line's pills stay under it.
    for (name, background) in [("mini-editor", MiniBackground()), ("mini-editor-bg", makeBackground(.glass, roundness: 0.6, tint: ember)),
                               ("mini-editor-record", MiniBackground())] {
        let mini = MiniState()
        mini.layout = MiniLayout(top: .key, line: [.tempo, .pitch])
        mini.background = background
        mini.songOnRecord = name == "mini-editor-record"
        let editor = MiniPlayerView(model: model, mini: mini, editing: true)
            .padding(18)
            .background(Color(red: 0.16, green: 0.13, blue: 0.14))
            .environment(\.renderingPreview, true)
        let renderer = ImageRenderer(content: editor)
        renderer.scale = 2
        if let image = renderer.nsImage, let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: dir).appending(path: "\(name).png"))
            renderBreathe()
        }
    }
    // Settings > Mini player > Background for a tinted glass, a colour and none. Its pickers, sliders and switches are
    // AppKit controls, which ImageRenderer leaves out, so these go through a window that never shows on screen.
    for scheme in [ColorScheme.light, .dark] {
        for (name, value) in [("glass", makeBackground(.glass, roundness: 0.6, tint: ember)), ("glass-untinted", makeBackground(.thin)),
                              ("colour", makeBackground(.colour, roundness: 0.3, tint: teal)), ("none", MiniBackground())] {
            let form = Form {
                Section("Background") { MiniBackgroundRows(background: .constant(value)) }
            }
            .formStyle(.grouped)
            renderOffscreen(form, size: CGSize(width: 520, height: 210), scheme: scheme,
                            to: URL(fileURLWithPath: dir).appending(path: "mini-background-\(name)-\(scheme == .dark ? "dark" : "light").png"))
        }
    }
    // Settings > General > Menu bar icon, with the wallpaper behind each tile.
    for scheme in [ColorScheme.light, .dark] {
        var icon = MenuBarIcon.always
        let form = Form {
            Section("Menu bar icon") { MenuBarIconTiles(icon: Binding(get: { icon }, set: { icon = $0 })) }
        }
        .formStyle(.grouped)
        renderOffscreen(form, size: CGSize(width: 520, height: 200), scheme: scheme,
                        to: URL(fileURLWithPath: dir).appending(path: "menubar-icon-\(scheme == .dark ? "dark" : "light").png"))
    }
    // Settings > Mini player > Layout, with the wallpaper behind each tile.
    for scheme in [ColorScheme.light, .dark] {
        var direction = MiniDirection.onRecord
        let form = Form {
            Section("Layout") { MiniDirectionTiles(direction: Binding(get: { direction }, set: { direction = $0 })) }
        }
        .formStyle(.grouped)
        renderOffscreen(form, size: CGSize(width: 520, height: 300), scheme: scheme,
                        to: URL(fileURLWithPath: dir).appending(path: "mini-layout-\(scheme == .dark ? "dark" : "light").png"))
    }
    // The whole editor of Settings > Mini player, with its tray, in both schemes.
    for scheme in [ColorScheme.light, .dark] {
        let pane = MiniLayoutEditor(prefs: Preferences.shared)
            .frame(width: 440)
            .padding(18)
            .background(scheme == .dark ? Color(white: 0.17) : Color(white: 0.95))
            .environment(\.colorScheme, scheme)
            .environment(\.renderingPreview, true)
        let renderer = ImageRenderer(content: pane)
        renderer.scale = 2
        if let image = renderer.nsImage, let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: dir).appending(path: "mini-settings-\(scheme == .dark ? "dark" : "light").png"))
            renderBreathe()
        }
    }
}

/// Draws a view in a window that never shows on screen. Unlike ImageRenderer, this also draws AppKit controls.
@MainActor func renderOffscreen(_ view: some View, size: CGSize, scheme: ColorScheme, to url: URL) {
    let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
    host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
    let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -10000, y: -10000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    // The Form lays its rows out over a few turns of the run loop.
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    host.layoutSubtreeIfNeeded()
    if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        renderBreathe()
    }
    window.contentView = nil
}

/// Render mode draws every picture during launch, without going back to the event loop, and macOS then reported
/// Muskey as not responding while a render of every state ran for minutes. Each picture written lets AppKit take the
/// events that came in meanwhile.
@MainActor func renderBreathe() {
    for _ in 0 ..< 200 {
        guard let event = NSApp.nextEvent(matching: .any, until: nil, inMode: .default, dequeue: true) else { return }
        NSApp.sendEvent(event)
    }
}

/// The pictures of the tiles of Settings > HUD, as Settings draws them, in both schemes.
@MainActor func renderHUDTilePictures(to dir: String) {
    let tiles: [(String, Bool, Bool, Bool, (shown: Bool, style: WaveformStyle)?)] = [
        ("wide", false, false, false, nil), ("card", true, false, false, nil), ("keys", false, false, true, nil),
        ("keys-relative", false, true, true, nil), ("waveform-off", false, false, true, (false, .ribbon)), ("waveform-strip", false, false, true, (true, .strip)),
    ]
    for (name, card, relative, keysOnly, waveform) in tiles {
        for scheme in [ColorScheme.light, .dark] {
            let size = CGSize(width: 272, height: card ? 150 : keysOnly ? 130 : 150)
            guard let picture = HUDSample.picture(card: card, relative: relative, keysOnly: keysOnly, waveform: waveform, scheme: scheme, size: size, scale: 2),
                  let tiff = picture.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
            else { continue }
            try? png.write(to: URL(fileURLWithPath: dir).appending(path: "hud-tiles-\(name)-\(scheme == .dark ? "dark" : "light").png"))
        }
    }
}

@MainActor func renderPreviews(to dir: String) {
    // `--render-only TEXT` renders only the states whose file name holds TEXT, and `--render-waveform FILE` draws the
    // waveform from a file of the waveform cache instead of the made-up one, for comparing a few variants on real songs.
    let only = TestFlags.value("--render-only")
    let realWaveform = TestFlags.value("--render-waveform").flatMap { FileManager.default.contents(atPath: $0) }
        .flatMap { try? JSONDecoder().decode(SongWaveform.self, from: $0) }
    if only == nil || only?.hasPrefix("mini") == true { renderMiniPreviews(to: dir) }
    if only == nil || only?.hasPrefix("albums") == true { renderAlbumPreviews(to: dir) }
    if only == nil || only?.hasPrefix("hud-tiles") == true { renderHUDTilePictures(to: dir) }
    if only == nil || only?.hasPrefix("jump") == true { renderJumpPreviews(to: dir) }
    let csm = EKResult(pitchClass: 1, minor: 1, strength: 0.8)
    let a = EKResult(pitchClass: 9, minor: 0, strength: 0.8)
    // Name, phase, key, progress, shift, picking, relative, Lock Key.
    let states: [(String, HUDModel.Phase, EKResult?, Double, Int, Bool, Bool, Bool)] = [
        ("listening-start", .listening, nil, 0.1, 0, false, false, false),
        ("listening-Csm", .listening, csm, 0.5, 0, false, false, false),
        ("listening-Csm+2", .listening, csm, 0.5, 2, false, false, false),
        ("done-Csm", .done, csm, 1, 0, false, false, false),
        ("done-Bb", .done, EKResult(pitchClass: 10, minor: 0, strength: 0.8), 1, 0, false, false, false),
        ("done-G", .done, EKResult(pitchClass: 7, minor: 0, strength: 0.8), 1, 0, false, false, false),
        ("done-Csm+2", .done, csm, 1, 2, false, false, false),
        ("listening-picking-Csm+2", .listening, csm, 0.4, 2, true, false, false),
        ("picking-Csm", .done, csm, 1, 0, true, false, false),
        ("picking-Csm-3", .done, csm, 1, -3, true, false, false),
        ("picking-Csm+7", .done, csm, 1, 7, true, false, true),
        ("picking-G+1", .done, EKResult(pitchClass: 7, minor: 0, strength: 0.8), 1, 1, true, false, false),
        // Control-C from A major: C minor in the second row, the relative of E♭ major, kept for the next songs.
        ("picking-A-to-Cm", .done, a, 1, -6, true, true, true),
        // A new song with C minor kept, before its first estimate: it plays in its own key, and the row still has the
        // last song's keys.
        ("listening-waiting-Cm", .listening, a, 0.1, 0, true, false, true),
        ("idle", .idle, nil, 0, 0, false, false, false),
    ]
    // Each state with no song, then with a song and its cover, then with a song that has no cover.
    let track = NowPlaying.Track(title: "Paper Lanterns", artist: "Mira Vale", album: "Low Tide Radio", duration: 238, elapsed: 102, timestamp: Date().timeIntervalSince1970, rate: 0, bundleID: nil)
    let cover = sampleCover()
    // Made-up lines for the lyrics panel.
    let sampleLyrics: [(Double, String)] = [
        (12, "Paper lanterns over the harbour"), (16.5, "Drifting slow across the tide"), (21, "Every light a little promise"),
        (25.5, "Burning low on the other side"), (30, ""), (34, "Hold the line until the morning"),
        (38.5, "Count the boats along the shore"), (43, "If the wind should change direction"), (47.5, "We'll be singing it once more"),
    ]
    var long = track
    long.title = "Paper Lanterns (Extended Version, Recorded Live at the Harbour Hall)"
    let songs: [(String, NowPlaying.Track?, NSImage?)] = [("", nil, nil), ("-song", track, cover), ("-nocover", track, nil), ("-long", long, cover)]
    // The single card for the states that change it most, with a song, and the shortcuts once from each layout.
    let cardStates = ["listening-start", "listening-Csm", "done-Csm+2", "picking-Csm-3", "picking-A-to-Cm", "listening-waiting-Cm", "idle"]
    let dockedVariants: Set = ["-clean", "-option", "-shift", "-key-hover", "-labels", "-lyrics", "-lyrics-idle", "-lyrics-stems", "-lyrics-stems-button", "-stems", "-stems-accurate",
                               "-stems-idle", "-stems-button", "-stems-waiting", "-stems-failed", "-notes-picker", "-notes-picker-region", "-notes-outside",
                               "-waveform-off", "-waveform-strip", "-waveform-lanes", "-waveform-hover", "-loop", "-mic-recording", "-queue", "-album",
                               "-tempo", "-lock", "-lock-hover", "-paused", "-arriving", "-blend", "-blend-liked"]
    for (name, phase, result, progress, shift, picking, relative, keep) in states {
        for (suffix, song, artwork) in songs {
        for layout in ["", "-card", "-card-shortcuts", "-shortcuts", "-docked", "-docked-shortcuts"] {
            if layout.isEmpty {
                // Only a few states with a song, and the cover-less record once.
                if song != nil, !["listening-start", "done-Csm+2", "picking-Csm-3", "picking-A-to-Cm", "listening-waiting-Cm"].contains(name) { continue }
                if song != nil, artwork == nil || suffix == "-long", name != "picking-Csm-3" { continue }
            } else if layout == "-docked" {
                // The wide layout in the library, as wide as the vinyl cabinet above it: a few states with a song, the long
                // title once, a key with no record, and Nothing playing.
                guard suffix == "-song" && ["listening-start", "done-Csm+2", "picking-Csm-3", "picking-A-to-Cm", "listening-waiting-Cm"].contains(name)
                    || suffix == "-long" && name == "picking-Csm-3" || suffix.isEmpty && ["idle", "picking-Csm-3"].contains(name) else { continue }
            } else {
                guard cardStates.contains(name), suffix == "-song" || (suffix.isEmpty && ["listening-start", "idle"].contains(name)) else { continue }
                if layout.hasSuffix("-shortcuts"), name != "picking-Csm-3" { continue }
            }
        // Two states once more without the relative keys, once more with Option held, and once with the lyrics.
        for variant in ["", "-clean", "-option", "-lyrics", "-lyrics-estimated", "-lyrics-heard", "-lyrics-downloading", "-lyrics-loading",
                        "-lyrics-missing", "-lyrics-instrumental", "-lyrics-failed", "-lyrics-nosong", "-stems", "-stems-solo", "-stems-volume", "-stems-waiting",
                        "-stems-accurate", "-stems-accurate-eight", "-stems-accurate-few", "-stems-accurate-idle",
                        "-stems-failed", "-stems-button", "-stems-option", "-blend", "-blend-liked", "-blend-disliked", "-blend-labels", "-blend-paused", "-skip", "-skip-paused", "-tempo", "-tempo-return", "-lock", "-lock-off", "-lock-hover", "-lock-chord", "-saving", "-recording", "-mic", "-mic-fallback", "-mic-recording", "-mic-processing", "-lyrics-focus-skip", "-labels", "-lyrics-stems", "-lyrics-stems-button", "-lyrics-focus", "-lyrics-focus-stems", "-lyrics-focus-separate", "-lyrics-focus-keys", "-paused", "-lyrics-focus-paused", "-lyrics-waiting", "-lyrics-focus-waiting", "-lyrics-focus-rewind", "-lyrics-focus-restart", "-lyrics-focus-loading", "-lyrics-focus-ending", "-arriving", "-lyrics-focus-arriving", "-stems-idle", "-lyrics-idle", "-lyrics-focus-idle", "-key-hover", "-waveform-off", "-waveform-strip", "-waveform-zoom", "-waveform-lanes", "-waveform-streamed", "-waveform-stems", "-waveform-hover", "-waveform-hover-zoom", "-waveform-hover-loop-zoom", "-lanes-hover-loop-zoom", "-waveform-hover-loop", "-waveform-hover-stems", "-lanes-one", "-lanes-four", "-lanes-zoom", "-lanes-loop", "-lanes-loop-zoom", "-lanes-stems", "-lanes-loop-hover", "-lanes-separating", "-loop", "-loop-armed", "-loop-zoom", "-loop-hover", "-stems-loop-hover", "-lyrics-loop", "-lyrics-focus-loop", "-lyrics-chords", "-lyrics-chords-off", "-lyrics-focus-chords", "-lyrics-seek", "-lyrics-stems-seek", "-lyrics-stems-chords", "-queue", "-queue-labels", "-album", "-album-labels", "-turn", "-turn-album", "-record-hints", "-record-hints-album", "-queue-drop", "-queue-drop-next", "-queue-drop-now", "-drop-live", "-notes-picker", "-notes-picker-region", "-notes-picker-whole", "-notes-outside-region", "-notes-outside-region-whole", "-notes-download", "-notes-outside", "-notes-outside-none", "-notes-outside-long", "-shift", "-lyrics-fix", "-lyrics-fix-working", "-lyrics-fix-checking", "-lyrics-fix-found", "-lyrics-fix-applied", "-lyrics-fix-ontime", "-lyrics-fix-unknown", "-lyrics-fix-failed", "-lyrics-focus-fix-found", "-lyrics-fix-hover", "-lyrics-fix-found-hover", "-lyrics-fix-applied-hover", "-lyrics-fix-idle", "-lyrics-fix-idle-hover", "-lyrics-fix-nudged", "-lyrics-focus-fix-found-hover"] {
            // The stems once without a record too, where the key column sets the height of the wide glass.
            let noRecord = suffix.isEmpty && layout.isEmpty && ["-stems", "-stems-button"].contains(variant)
            // Karaoke's record once more with a long title, and with no cover.
            let karaokeSong = variant == "-lyrics-focus" && ["-long", "-nocover"].contains(suffix)
            // The glyphs on the record once more over a plain label, the lightest cover there is.
            let lightCover = variant.hasPrefix("-skip") && suffix == "-nocover"
            if !variant.isEmpty, !["picking-Csm-3", "picking-A-to-Cm"].contains(name) || (suffix != "-song" && !noRecord && !karaokeSong && !lightCover) || layout.hasSuffix("-shortcuts") { continue }
            if variant.hasPrefix("-lyrics") || variant.hasPrefix("-stems"), name != "picking-Csm-3" { continue }
            // In the library, the variants that change the rows of the key column, the hints that come and go, the back of
            // the record and the buttons in the corners.
            if layout == "-docked", !variant.isEmpty, name != "picking-Csm-3" || suffix != "-song" || !dockedVariants.contains(variant) { continue }
            // A trailing $ asks for that one state alone.
            if let only, only.hasSuffix("$") ? "\(name)\(suffix)\(layout)\(variant)" != only.dropLast() : !"\(name)\(suffix)\(layout)\(variant)".contains(only) { continue }
        for (scheme, backdrop) in [("light", Color(white: 0.93)), ("dark", Color(white: 0.12))] {
            let model = HUDModel()
            model.newVersion = TestFlags.value("--update-version")
            // The renders show both rows, and the "-clean" ones the single row that new installs start with.
            model.relativeKeys = variant != "-clean"
            // The renders show the hints as the pointer over the HUD does, and the "-idle" ones as they are without it.
            model.keysActive = !variant.hasSuffix("-idle")
            // A new song that is heard in 4 of its 6 seconds of waiting.
            if variant.hasSuffix("-arriving") { model.songArriving = Date().addingTimeInterval(-2) ... Date().addingTimeInterval(4) }
            model.flipped = variant == "-option" || variant == "-stems-option"
            model.accidentals = variant == "-shift"
            // Like and Dislike in the corners under the record and under the card's ring.
            if variant.hasPrefix("-blend") { model.blendVerdict = BlendVerdict(kind: variant == "-blend-liked" ? .liked : variant == "-blend-disliked" ? .excluded : nil) { _ in } }
            // A song in another key can be saved, so its renders show the Save button.
            model.savable = shift != 0 && suffix == "-song"
            if variant.hasPrefix("-lyrics") {
                model.lyricsShown = true
                let text = sampleLyrics.map { "[00:\(String(format: "%05.2f", $0.0))] \($0.1)" }.joined(separator: "\n")
                var lyrics = variant == "-lyrics" || variant.hasSuffix("-loop") || variant.contains("-chords") || variant.contains("-fix") ? Lyrics.parse(lrc: text) : Lyrics.estimate(plain: sampleLyrics.map(\.1).joined(separator: "\n"), duration: 238)
                lyrics?.source = variant.hasPrefix("-lyrics-focus") ? .lrcRed(isrc: "USQX91300108") : .lrclib
                model.lyrics = switch variant {
                case "-lyrics-loading": .loading
                case "-lyrics-missing": .notFound
                case "-lyrics-instrumental": .instrumental
                case "-lyrics-failed": .failed
                case "-lyrics-nosong": .none
                case "-lyrics-heard": lyrics.map { .found(Lyrics(lines: $0.lines, timing: .heard)) } ?? .notFound
                // Whisper waits for its first phrase, 23 seconds before the song steps back.
                case "-lyrics-waiting", "-lyrics-focus-waiting": .found(Lyrics(lines: [], timing: .written))
                default: lyrics.map { .found($0) } ?? .notFound
                }
                model.lyricsDownloading = variant == "-lyrics-downloading"
                // The Fix timing pill in each of its states, beside the credit of lyrics with times.
                model.lyricsTiming = switch variant {
                case "-lyrics-fix": .unchecked
                case "-lyrics-fix-working": .working(0.42)
                case "-lyrics-fix-checking": .working(nil)
                case "-lyrics-fix-found", "-lyrics-focus-fix-found", "-lyrics-focus-fix-found-hover": .found(3.98)
                case "-lyrics-fix-applied", "-lyrics-fix-applied-hover": .found(3.98)
                case "-lyrics-fix-found-hover": .found(3.98)
                case "-lyrics-fix-hover": .unchecked
                case "-lyrics-fix-idle", "-lyrics-fix-idle-hover", "-lyrics-fix-nudged": .idle
                // The chords sit between the On time pill and the source.
                case "-lyrics-fix-ontime", "-lyrics-chords", "-lyrics-chords-off", "-lyrics-focus-chords", "-lyrics-stems-chords": .onTime
                case "-lyrics-fix-unknown": .unknown
                case "-lyrics-fix-failed": .failed
                default: nil
                }
                model.lyricsShift = variant.hasPrefix("-lyrics-fix-applied") ? 3.98 : variant == "-lyrics-fix-nudged" ? -1 : 0
                model.lyricsTimingKept = (variant.hasPrefix("-lyrics-fix") || variant.hasPrefix("-lyrics-focus-fix")) && !["-lyrics-fix", "-lyrics-fix-hover", "-lyrics-fix-idle", "-lyrics-fix-idle-hover"].contains(variant)
                model.lyricsTimingHover = variant.hasSuffix("-hover")
                model.lyricsWriting = variant.hasSuffix("-waiting")
                model.lyricsWaiting = variant.hasSuffix("-waiting") ? 23 : nil
                model.lyricsFocus = variant.hasPrefix("-lyrics-focus")
                // The key row and the instruments as the pointer over the key or the cover shows them.
                model.karaokeKeys = variant == "-lyrics-focus-keys"
                model.karaokeStems = variant == "-lyrics-focus-stems" || variant == "-lyrics-focus-separate"
                model.lyricLine = 3
                // Karaoke's countdown while the vocals are separated: before the song rewinds to where karaoke opened,
                // before it starts over, and while the model loads.
                model.karaokeCountdown = switch variant {
                case "-lyrics-focus-rewind": KaraokeCountdown(seconds: 4, total: 6, restart: false, rewind: 6)
                case "-lyrics-focus-restart": KaraokeCountdown(seconds: 4, total: 6, restart: true, rewind: 6)
                case "-lyrics-focus-loading": KaraokeCountdown(seconds: nil, total: 6, restart: false, rewind: nil)
                // The last second, with the ring at its reddest.
                case "-lyrics-focus-ending": KaraokeCountdown(seconds: 1, total: 6, restart: true, rewind: 6)
                default: nil
                }
            }
            // The accurate stems of a song: all twelve with Other, eight, or six in one row.
            Stem.playingAccurate = switch variant {
            case "-stems-accurate", "-stems-accurate-idle": [.vocals, .drums, .bass, .piano, .acousticGuitar, .electricGuitar, .keys, .strings, .winds, .mallets, .effects, .other]
            case "-stems-accurate-eight": [.vocals, .drums, .bass, .acousticGuitar, .electricGuitar, .keys, .strings, .other]
            case "-stems-accurate-few": [.vocals, .drums, .bass, .acousticGuitar, .strings, .other]
            default: nil
            }
            if variant.contains("-stems") || variant == "-lyrics-focus-separate" {
                model.stemsAvailable = true
                // Vocals and drums muted, or only the guitar playing, with the levels of a loud passage. The button
                // shows before the song is separated.
                switch variant {
                case "-stems-solo": model.stemsMuted = Set(Stem.allCases).subtracting([.guitar])
                case "-stems-failed": model.stemsFailed = true
                case "-stems-button", "-lyrics-stems-button", "-lyrics-focus-separate": break
                default: model.stemsMuted = [.vocals, .drums]
                }
                model.stemsEngaged = variant != "-stems-failed" && !variant.hasSuffix("-stems-button") && variant != "-lyrics-focus-separate"
                model.stemsProgress = variant == "-stems-waiting" ? .separating(0.6) : nil
                // Made-up levels of a loud passage.
                if variant != "-stems-waiting" { model.stemMeters.levels = [0.13, 0.2, 0.025, 0.16, 0.05, 0.07, 0.09, 0.11, 0.06, 0.08, 0.12, 0.04, 0.02, 0.05] }
                // Volumes from a scroll: louder bass, quieter piano and guitar, and a muted stem at another volume.
                if variant == "-stems-volume" { model.stemVolumes = [.bass: 1.35, .piano: 0.4, .guitar: 0.7, .drums: 0.6] }
            }
            model.card = layout.hasPrefix("-card")
            model.shortcuts = layout.hasSuffix("-shortcuts")
            model.docked = layout.hasPrefix("-docked")
            model.phase = phase
            model.key = result.flatMap(DetectedKey.init)
            model.progress = progress
            model.shift = shift
            model.picking = picking
            model.relative = relative
            model.keepKey = keep
            model.track = song
            model.artwork = artwork
            // The made-up waveform, whole, zoomed in, in the lanes of the stems, or half heard as a song from another
            // player is while it plays.
            if var song {
                var waveform = HUDSample.waveform
                if variant == "-waveform-lanes" || variant == "-waveform-hover-stems" || variant.hasPrefix("-lanes") && variant != "-lanes-separating" {
                    // The guitar is silent for the first third of the song, and the winds are only the bleed of the
                    // other instruments, which the lanes draw as silence.
                    let count = waveform.levels.count
                    waveform.stems = Dictionary(uniqueKeysWithValues: Stem.allCases.map { stem in
                        (stem.rawValue, Data(waveform.levels.enumerated().map { i, level in
                            if stem == .winds { return UInt8(4 + i % 9) }
                            if stem == .guitar, i < count / 3 { return UInt8(3 + i % 7) }
                            return UInt8(max(1, Double(level) * (0.35 + 0.65 * abs(sin(Double(i) / Double(180 + stem.rawValue * 47))))))
                        }))
                    })
                }
                if variant == "-waveform-streamed" { for i in Int(Double(waveform.levels.count) * 0.46) ..< waveform.levels.count { waveform.levels[i] = 0 } }
                if let realWaveform {
                    waveform = realWaveform
                    song.duration = realWaveform.duration
                    song.elapsed = realWaveform.duration * 0.43
                    model.track = song
                }
                model.wave.waveform = waveform
            }
            model.waveformShown = variant != "-waveform-off"
            model.waveformStyle = variant == "-waveform-strip" ? .strip : .ribbon
            model.wave.zoom = variant == "-waveform-zoom" || variant == "-waveform-hover-zoom" || variant.hasSuffix("-zoom") && variant.hasPrefix("-lanes") ? 10 : 1
            model.wave.lanes = variant == "-waveform-lanes" || variant.hasPrefix("-lanes")
            // ⌥W waits for the stems of the whole song.
            model.wave.lanesSeparating = variant == "-lanes-separating" ? 0.42 : nil
            model.wave.laneStems = switch variant {
            case "-lanes-one": [.guitar]
            case "-lanes-four": [.vocals, .bass, .guitar, .winds]
            default: [.vocals, .guitar]
            }
            // A song from Muskey Player, which can seek, so the lyrics list ← → for 5 s.
            // The waveform's keys show its arrows only for a song that can move.
            if variant.hasSuffix("-seek") || variant.hasPrefix("-waveform-hover") || variant.hasPrefix("-lanes-hover") { model.seekable = true }
            // The keys of the waveform, which show while the pointer is over it.
            model.wave.hovered = variant.hasPrefix("-waveform-hover") || variant.hasPrefix("-lanes-hover")
            // The B end of the region loop under the pointer: its arrows, its time and the thicker line.
            LoopFlags.hoveredInRenders = variant.hasSuffix("-loop-hover") ? .end : nil
            model.wave.loopEnd = LoopFlags.hoveredInRenders
            // A region loop with the dashed lines of the presses, one still waiting for its end, and one over lyric lines.
            if variant.hasSuffix("loop") || variant.hasPrefix("-loop") || variant.hasSuffix("-loop-hover") || variant.hasPrefix("-lanes-loop")
                || variant.hasPrefix("-waveform-hover-loop") || variant.hasPrefix("-lanes-hover-loop") {
                model.loop = variant.contains("lyrics") ? LoopRegion(start: 16.5, end: 30)
                    : LoopRegion(start: 86.2, end: variant == "-loop-armed" ? nil : 110.4, startPress: 86.6, endPress: variant == "-loop-armed" ? nil : 110.1)
                if variant == "-loop-zoom" { model.wave.zoom = 6 }
                // A close-up that holds the loop still, with its bars numbered for the keys 1 to 9.
                if variant == "-waveform-hover-loop-zoom" { model.wave.zoom = 8 }
            }
            // Chords over the lyrics, two semitones down with a capo on the second fret.
            if variant.hasSuffix("-chords") {
                model.chords = [(0, 9, true), (8, 5, false), (12.5, 0, false), (16.6, 7, false), (21, 9, true), (25, 2, true), (29.2, 4, false), (33, 9, true),
                                (37, 5, false), (41.5, 0, false), (45, 7, false), (50, 4, false)].map { ChordMark(time: $0.0, root: $0.1, minor: $0.2) }
                model.shift = -2
                model.capo = 2
                model.chordsFound = true
            }
            // The same song with the chords hidden by the Chords pill.
            if variant.hasSuffix("-chords-off") {
                model.chordsFound = true
                model.shift = -2
                model.capo = 2
            }
            // The queue on the back of the record, with two songs selected, and a drag of songs over the HUD.
            if variant.hasPrefix("-queue") {
                model.queue = HUDSample.queue
                model.queueCurrent = model.queue[1].id
                model.queueShown = variant == "-queue" || variant == "-queue-labels"
                model.queueSelection = variant == "-queue" ? [model.queue[3].id, model.queue[4].id] : []
                if variant.hasPrefix("-queue-drop") {
                    model.dropTargeted = true
                    model.dropZone = variant == "-queue-drop-next" ? .addNext : variant == "-queue-drop-now" ? .playNow : .add
                }
            }
            // The album of a song opened alone, on the back of the record, the record half turned by a swipe, and the
            // record's hints while the pointer rests on it.
            if variant.hasPrefix("-album") || variant.hasPrefix("-turn") || variant.hasPrefix("-record-hints") {
                let album = HUDSample.queue.enumerated().map { index, song in
                    var song = song
                    song.album = "Low Tide Radio"
                    song.title = index == 6 ? "Slow Parade (Reprise)" : song.title
                    song.duration = song.duration ?? 192
                    return song
                }
                let alone = variant.hasSuffix("-album") || variant.hasPrefix("-album")
                model.queue = alone ? [album[1]] : HUDSample.queue
                model.queueCurrent = model.queue.count == 1 ? model.queue[0].id : model.queue[1].id
                model.album = SongAlbum(name: "Low Tide Radio", artist: "Mira Vale", folder: URL(fileURLWithPath: "/Music"), songs: album, file: album[1].url)
                model.backSide = alone ? .album : .queue
                model.albumShown = variant.hasPrefix("-album")
                model.albumSelection = variant.hasPrefix("-album") ? album[3].id : nil
                model.turn.axis = .upDown
                model.turn.held = variant == "-turn" ? 0.42 : variant == "-turn-album" ? 0.62 : nil
                model.recordHintsShown = variant.hasPrefix("-record-hints")
                model.overDisc = model.recordHintsShown
                if model.recordHintsShown {
                    model.seekable = true
                    model.restartable = true
                }
            }
            // A drag of songs over a song from another app, which has no queue: Play Now alone.
            model.otherPlayer = variant == "-drop-live"
            if variant == "-drop-live" { model.dropTargeted = true }
            // T's stem picker, with both models installed, with a model to download, and for a song outside Muskey
            // Player.
            if variant.hasPrefix("-notes") {
                // A song from another app: 72 seconds heard, nothing heard yet, and one too long to keep.
                let outside = variant.hasPrefix("-notes-outside")
                // The live picker picks Vocals, the longest name for its button.
                // A region loop of 12.5 seconds, picked first, and the whole song picked in its place.
                let region = variant.contains("-region") || variant == "-notes-picker-whole"
                model.notesPicking = NotesPicking(stems: [.vocals, .bass, .guitar, .piano, .winds, .other], selected: outside ? .vocals : .bass,
                                                  available: variant != "-notes-outside-long", duration: variant == "-notes-outside-long" ? 1500 : song?.duration ?? 222,
                                                  heard: outside ? (variant == "-notes-outside" || region ? 72 : 0) : nil,
                                                  missing: variant == "-notes-download" ? 33_437_377 : nil, region: region ? 62.4 ... 74.9 : nil,
                                                  wholeSong: variant.hasSuffix("-whole"))
            }
            if variant == "-waveform-stems" {
                model.stemsAvailable = true
                model.stemsEngaged = true
                model.stemsMuted = [.vocals]
                model.stemMeters.levels = [0.13, 0.2, 0.025, 0.16, 0.05, 0.07, 0.09]
            }
            // A finished listen found the tempo of the song, and a listen still running hasn't yet.
            if phase == .done { model.tempo = SongTempo(song: song?.song, bpm: 124) }
            // A song in Muskey Player at 85 % of its speed.
            model.speedAdjustable = variant.hasPrefix("-tempo")
            model.speed = variant == "-tempo" ? 0.85 : 1
            // Lock Tempo and Lock Instruments on beside Lock Key, or every lock off. The lock opens as a pointer that
            // rests on it opens it, and as K opens it, with Lock Instruments off then.
            model.keepTempo = ["-lock", "-lock-hover", "-lock-chord"].contains(variant)
            model.keepInstruments = ["-lock", "-lock-hover"].contains(variant)
            if variant == "-lock-off" { model.keepKey = false }
            model.lockHovered = variant == "-lock-hover"
            model.lockChord = variant == "-lock-chord"
            // A slowed song on its way back to 100 %, with the ring on the tempo pill part filled.
            model.tempoReturn = variant == "-tempo-return" ? 0.6 : nil
            // A save of the song in progress, rendered or recorded, which covers the HUD.
            // A recording from the microphone: 54 s of talk, a song and noise, while it records, and once it plays.
            model.mic = variant.hasPrefix("-mic") && variant != "-mic-recording" && variant != "-mic-processing"
                ? MicState(analysis: RecordingAnalysis.sample(), seconds: 54, key: variant == "-mic" ? DetectedKey(pitchClass: 1, minor: true) : nil,
                           hotkey: Shortcut.mic.symbols, device: "MacBook Pro Microphone", tried: variant == "-mic-fallback" ? "Studio Display Microphone" : nil)
                : nil
            model.recording = ["-mic-recording", "-mic-processing"].contains(variant) ? RecordingAnalysis.sample() : nil
            // A recording that just stopped, while its key is read from the file.
            if variant == "-mic-processing" {
                model.phase = .listening
                model.picking = false
                model.key = nil
                model.pending = nil
            }
            if variant.hasPrefix("-mic") { model.micMeter.take(level: -16, seconds: 54.1) }
            model.saving = variant == "-saving" ? SavingState(name: "Paper Lanterns (C minor, 90%)", progress: 0.42, left: nil)
                : variant == "-recording" ? SavingState(name: "Paper Lanterns (no vocals)", progress: nil, left: "2:15 left") : nil
            // The arm on the record, or lifted off it with the pause glyph that Space shows.
            model.playing = !variant.hasSuffix("-paused")
            if variant.hasSuffix("-paused") { model.playFlash = PlayFlash(playing: false, id: 1) }
            if variant.hasSuffix("-skip") { model.playFlash = PlayFlash(playing: true, id: 1, skip: 1) }
            // The pill that Lock Key shows after it moved a new song.
            if name == "picking-A-to-Cm" { model.moved = KeyMove(from: DetectedKey(pitchClass: 9, minor: false), to: DetectedKey(pitchClass: 0, minor: true)) }
            if name == "listening-waiting-Cm" { model.pending = DetectedKey(pitchClass: 0, minor: true) }
            let view = HUDView(model: model)
                .frame(width: HUDPanel.size.width, height: HUDPanel.size.height)
                .background(backdrop)
                .environment(\.colorScheme, scheme == "dark" ? .dark : .light)
                .environment(\.renderingPreview, true)
                .environment(\.cornerLabelsShown, variant == "-labels" || variant == "-blend-labels" || variant == "-queue-labels" || variant == "-album-labels")
                .environment(\.recordHovered, variant.contains("-skip"))
                .environment(\.keyPillExpanded, variant == "-key-hover")
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: dir).appending(path: "\(name)\(suffix)\(layout)\(variant)-\(scheme).png"))
                renderBreathe()
            }
        }
        }
        }
        }
    }
    // The pill at the top right of the screen for a song that Muskey opens.
    let pills: [(String, OpenActivity)] = [
        ("pill-downloading", .opening(step: .downloading, name: "Never Gonna Give You Up", artist: "Rick Astley", progress: 0.45)),
        ("pill-starting", .opening(step: .reading, name: "youtube.com", progress: nil)),
        ("pill-installing", .installing(progress: 0.3)), ("pill-failed", .failed(name: "Never Gonna Give You Up")),
        ("pill-needs-downloader", .needsDownloader(name: "youtube.com")), ("pill-install-failed", .installFailed), ("pill-unplayable", .unplayable(name: "Concert.mkv")),
        // Add Album, while it adds, once it was added into the synced folder or into Downloads, and after it failed.
        ("pill-album-adding", .addingAlbum(name: "Harbour Lights", detail: "3 of 12", progress: 0.27, finished: 3)),
        ("pill-album-adding-first", .addingAlbum(name: "Harbour Lights", detail: "0 of 12", progress: 0.04)),
        ("pill-album-added", .albumAdded(name: "Harbour Lights", inDownloads: false)),
        ("pill-playlist-syncing", .syncingPlaylist(name: "Road Trip", songs: 2, detail: "1 of 2", progress: 0.4, finished: 1)),
        ("pill-playlist-reading", .syncingPlaylist(name: "Road Trip", songs: 0, detail: nil, progress: nil)),
        ("pill-playlist-synced", .playlistSynced(name: "Road Trip", songs: 2)),
        ("pill-album-downloads", .albumAdded(name: "Harbour Lights", inDownloads: true)),
        ("pill-album-in-library", .albumAdded(name: "Harbour Lights", inDownloads: false, inLibrary: 3)),
        ("pill-song-in-library", .songInLibrary(name: "Paper Lanterns")),
        ("pill-album-failed", .albumFailed(name: "Harbour Lights")),
        // The ✕ of an album once songs finished, with a long name and two digits, Keep's pill after it, and an album
        // that Keep or Delete ends.
        ("pill-album-adding-long", .addingAlbum(name: "Songs from the Lighthouse at the End of the Harbour (Deluxe Edition)", detail: "12 of 20",
                                                progress: 0.6, finished: 12)),
        ("pill-album-kept", .albumKept(name: "Harbour Lights", songs: 3, inDownloads: false)),
        ("pill-album-ending", .addingAlbum(name: "Harbour Lights", detail: "3 of 12", progress: 0.27, stoppable: false)),
        // The link hotkey: a song before and after its page names it, added, failed, a list that isn't an album, and
        // the two failures that come before any download.
        ("pill-song-starting", .addingSong(name: "song", progress: nil)), ("pill-song-adding", .addingSong(name: "Paper Lanterns", progress: 0.45)),
        ("pill-song-queued", .addingSong(name: "Paper Lanterns", progress: 0.45, queued: 2)),
        ("pill-song-added", .songAdded(name: "Paper Lanterns")), ("pill-song-failed", .songFailed(name: "Paper Lanterns", retry: true)),
        ("pill-song-list", .songFailed(name: "Road Trip", retry: false)), ("pill-no-link", .noLink), ("pill-no-library", .noLibrary),
    ]
    // Open URL, empty, with a link that was downloaded before and the songs under it, and after Return on text
    // that can't be opened.
    let recent = [
        OpenLocationModel.Recent(title: "Never Gonna Give You Up", artist: "Rick Astley", site: "youtube.com"),
        OpenLocationModel.Recent(title: "Midnight City", artist: "M83", site: "soundcloud.com"),
        OpenLocationModel.Recent(title: "Around the World", artist: "Daft Punk", site: "youtube.com"),
    ]
    let locations: [(String, String, [OpenLocationModel.Recent], Bool)] = [
        ("open-location-empty", "", [], false),
        ("open-location-recent", "https://www.youtube.com/watch?v=dQw4w9WgXcQ", recent, false),
        ("open-location-error", "not a link", recent, true),
        ("open-location-album", "https://music.youtube.com/playlist?list=OLAK5uy_example", recent, false),
    ]
    for (name, text, songs, submit) in locations {
        for (scheme, backdrop) in [("light", Color(white: 0.85)), ("dark", Color(white: 0.12))] {
            let model = OpenLocationModel()
            model.reset(text: text, recent: songs)
            if submit { model.submit() }
            let view = OpenLocationView(model: model)
                .frame(width: OpenLocationView.width + 40, height: songs.isEmpty ? 140 : 330)
                .padding(.top, 20)
                .background(backdrop)
                .environment(\.colorScheme, scheme == "dark" ? .dark : .light)
                .environment(\.renderingPreview, true)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: dir).appending(path: "\(name)-\(scheme).png"))
                renderBreathe()
            }
        }
    }
    // The HUD while a song opens, in the wide layout and on the card: each step, and each failure. With `-song`, a
    // song plays meanwhile and keeps its record, and with `-held`, the glass keeps the size that it had with that
    // record, here the size of a result with its keys.
    let openings: [(String, OpenActivity)] = [
        ("opening-reading", .opening(step: .reading, name: "youtube.com", progress: nil)),
        ("opening-downloading", .opening(step: .downloading, name: "Never Gonna Give You Up", artist: "Rick Astley", progress: 0.45)),
        ("opening-downloading-file", .opening(step: .downloading, name: "Moonlight Sonata", progress: 0.62)),
        ("opening-downloading-long", .opening(step: .downloading, name: "Paper Lanterns (Extended Version, Recorded Live at the Harbour Hall)",
                                              artist: "Mira Vale and the Low Tide Radio Orchestra of the Harbour Hall", progress: 0.07)),
        ("opening-converting", .opening(step: .converting, name: "Never Gonna Give You Up", artist: "Rick Astley", progress: nil)),
        ("opening-network-file", .opening(step: .reading, name: "Harbour Hall rehearsal take 3", progress: nil)),
        ("opening-installing", .installing(progress: 0.3)), ("opening-updating", .opening(step: .updating, name: "youtube.com", progress: nil)),
        ("opening-failed", .failed(name: "Never Gonna Give You Up")), ("opening-needs-downloader", .needsDownloader(name: "youtube.com")),
        ("opening-install-failed", .installFailed), ("opening-unplayable", .unplayable(name: "Concert.mkv")),
        ("opening-failed-long", .failed(name: "Paper Lanterns (Extended Version, Recorded Live at the Harbour Hall)")),
    ]
    let overSong: Set<String> = ["opening-reading", "opening-downloading", "opening-downloading-file", "opening-downloading-long", "opening-converting",
                                 "opening-installing", "opening-failed", "opening-unplayable"]
    for (name, activity) in openings {
        for song in ["", "-song", "-held"] where song.isEmpty || overSong.contains(name) && (song == "-song" || name.hasSuffix("downloading") || name.hasSuffix("failed")) {
        for layout in ["", "-card"] {
            if let only, !"\(name)\(song)\(layout)".contains(only.hasSuffix("$") ? String(only.dropLast()) : only) { continue }
            for (scheme, backdrop) in [("light", Color(white: 0.93)), ("dark", Color(white: 0.12))] {
                let model = HUDModel()
                model.newVersion = TestFlags.value("--update-version")
                model.phase = song.isEmpty ? .idle : .done
                model.card = layout == "-card"
                model.opening = OpeningState(activity)
                if !song.isEmpty {
                    model.track = HUDSample.track
                    model.artwork = HUDSample.cover
                    model.playing = true
                    model.openingOverSong = true
                    if song == "-held" { model.openingGlass = layout == "-card" ? CGSize(width: 344, height: 498) : CGSize(width: 786, height: 314) }
                }
                let view = HUDView(model: model)
                    .frame(width: HUDPanel.size.width, height: HUDPanel.size.height)
                    .background(backdrop)
                    .environment(\.colorScheme, scheme == "dark" ? .dark : .light)
                    .environment(\.renderingPreview, true)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                   let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: dir).appending(path: "\(name)\(song)\(layout)-\(scheme).png"))
                    renderBreathe()
                }
            }
        }
        }
    }
    // Nothing plays, and the record turned over to the recents, in both layouts, with the pointer over a row once.
    // `idle-sources` is the HUD that the hotkey opens without a listen, with Live system sound for a title.
    // `-docked` is the wide layout in the library.
    for (name, hover) in [("idle-recents", false), ("idle-recents-hover", true), ("idle-recents-front", false), ("idle-sources", false), ("idle-sources-labels", false)] {
        for layout in ["", "-card", "-docked"] {
            if let only, !"\(name)\(layout)".contains(only.hasSuffix("$") ? String(only.dropLast()) : only) { continue }
            for (scheme, backdrop) in [("light", Color(white: 0.93)), ("dark", Color(white: 0.12))] {
                let model = HUDModel()
                model.newVersion = TestFlags.value("--update-version")
                model.phase = .idle
                model.card = layout == "-card"
                model.docked = layout == "-docked"
                model.recents = HUDSample.queue
                // An album opened as a folder, kept in Recents as the folder.
                model.recents[2].folder = model.recents[2].url
                model.recents[2].title = "Low Tide Radio"
                model.recents[2].detail = "Mira Vale · 11 songs"
                model.recents[3].folder = model.recents[3].url
                model.recents[3].title = "Sunday Playlist"
                model.recents[3].artwork = nil
                model.recents[3].detail = "Saffron June · 42 songs"
                for at in [2, 3] { model.recents[at].key = nil; model.recents[at].bpm = nil }
                model.recentsShown = name != "idle-recents-front"
                model.recentsSelection = model.recents[0].id
                model.sources = name.hasPrefix("idle-sources")
                model.hotkeySymbols = "⌃⌘M"
                // `--render-mic-hotkey ⌃⌥⇧⌘M` checks that a longer hotkey leaves the keys out of the row.
                model.micHotkey = TestFlags.value("--render-mic-hotkey") ?? "⌃⌥⌘R"
                RecentsView.previewHover = hover ? model.recents[1].id : nil
                let view = HUDView(model: model)
                    .frame(width: HUDPanel.size.width, height: HUDPanel.size.height)
                    .background(backdrop)
                    .environment(\.colorScheme, scheme == "dark" ? .dark : .light)
                    .environment(\.renderingPreview, true)
                    .environment(\.cornerLabelsShown, name.hasSuffix("-labels"))
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                   let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: dir).appending(path: "\(name)\(layout)-\(scheme).png"))
                    renderBreathe()
                }
            }
        }
    }
    RecentsView.previewHover = nil
    for (name, activity) in pills {
        for (scheme, backdrop) in [("light", Color(white: 0.93)), ("dark", Color(white: 0.12))] {
            let model = ActivityPillModel()
            model.activity = activity
            let view = ActivityPillView(model: model)
                .frame(width: 460, height: 64)
                .background(backdrop)
                .environment(\.colorScheme, scheme == "dark" ? .dark : .light)
                .environment(\.renderingPreview, true)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: dir).appending(path: "\(name)-\(scheme).png"))
                renderBreathe()
            }
        }
    }
    exit(0)
}

extension AppDelegate {
    /// `--player-stems FILE --audio-capture undetermined|denied` plays the song in Muskey Player, or in the build of it that
    /// `--player-app` names, and goes through what a person does with its stems without the permission: Separate, a mute,
    /// a volume, a tempo, another app's song in between, and karaoke. Now Playing is made up, and nothing shows on screen.
    fileprivate func testPlayerStems(_ path: String) {
        connectStems()
        let own = NowPlaying.Track(title: "Song", artist: "Artist", duration: 60, elapsed: 0, timestamp: Date().timeIntervalSince1970, rate: 1, bundleID: FilePlayer.bundleID)
        let other = NowPlaying.Track(title: "Other Song", artist: "Artist", duration: 200, elapsed: 10, timestamp: Date().timeIntervalSince1970, rate: 1,
                                     bundleID: "com.example.player")
        func now(_ track: NowPlaying.Track) {
            nowPlaying.simulate(track)
            syncSpeed()
        }
        Task { @MainActor in
            var failures = 0
            func check(_ what: String, _ ok: Bool, asked: Int = 0) {
                let good = ok && AudioCapturePermission.asked == asked
                if !good { failures += 1 }
                let gains = filePlayer.stems.map { $0.gains.map { String(format: "%.1f", $0) }.joined(separator: " ") } ?? "none"
                print("\(good ? "PASS" : "FAIL")  \(what) | asked \(AudioCapturePermission.asked) times, in player \(stemsInPlayer), gains \(gains), \(filePlayer.pitchCents) cents, reminder \(model.captureReminder.map { $0.rawValue } ?? "none")")
                AudioCapturePermission.asked = 0
            }
            func wait(_ seconds: Double, _ done: () -> Bool) async -> Double {
                let began = Date()
                while !done(), Date().timeIntervalSince(began) < seconds { try? await Task.sleep(for: .milliseconds(20)) }
                return Date().timeIntervalSince(began)
            }
            func gain(_ stem: Stem) -> Float? {
                guard let request = filePlayer.stems, let held = playerStems?.cache.held, let i = held.firstIndex(of: stem) else { return nil }
                return request.gains[i]
            }
            func place() -> Double { nowPlaying.track?.position(at: Date()) ?? 0 }
            let undetermined = AudioCapturePermission.status == .undetermined
            model.stemsAvailable = StemModel.installed

            filePlayer.open([URL(fileURLWithPath: path)])
            _ = await wait(10) { filePlayer.hasSong }
            now(own)
            check("the song plays with nothing changed", filePlayer.hasSong && !stemsInPlayer && filePlayer.stems == nil)
            separate()
            let first = await wait(20) { filePlayer.stems != nil && playerStemsReady(from: place()) }
            check(String(format: "Separate plays the stems after %.1f s", first), stemsInPlayer && model.stemsEngaged && gain(.vocals) == 1)
            setStems([.vocals])
            check("the vocals are muted", gain(.vocals) == 0 && gain(.drums) == 1)
            setStemVolume(.drums, 0.5)
            check("the drums play at half volume", gain(.vocals) == 0 && gain(.drums) == 0.5)
            playSpeed(0.8)
            check("a slower tempo keeps the key and the stems", filePlayer.pitchCents == 386 && stemsInPlayer && gain(.vocals) == 0)
            let whole = await wait(30) { playerStems?.ready.first == 0 ..< (playerStems?.cache.frames ?? 0) && stemsCache.path == nil }
            check(String(format: "the whole song is separated after %.1f s more", whole), gain(.vocals) == 0 && gain(.drums) == 0.5 && filePlayer.stems?.ready.count == 1)
            now(other)
            check("another app's song ends the stems", !stemsInPlayer && !model.stemsEngaged && filePlayer.stems == nil && model.captureReminder == nil && !model.pitchFailed)
            setStems([.vocals])
            _ = await wait(0.2) { false }
            check("its stems need the permission", !stemsInPlayer && !model.stemsEngaged && model.captureReminder == .stems, asked: undetermined ? 1 : 0)
            now(own)
            check("the reminder leaves with the other song", model.captureReminder == nil)
            setStems([.vocals])
            check("a mute plays from the cache at once", stemsInPlayer && gain(.vocals) == 0 && playerStemsReady(from: place()))
            closeStems()
            check("the stems close", !stemsInPlayer && !model.stemsEngaged && filePlayer.stems == nil)
            restartForKaraoke()
            setStems([.vocals])
            restartForKaraoke()
            _ = await wait(3) { karaokeRestart == nil }
            check("karaoke starts the song over", karaokeRestart == nil && place() < 4 && gain(.vocals) == 0)
            resetAll()
            check("a reset plays the song as it was", !stemsInPlayer && filePlayer.stems == nil && filePlayer.pitchCents == 0)

            // A phone that listens in place of the Mac.
            func sound(_ seconds: Double) async -> Double {
                let before = filePlayer.phone?.received ?? 0, began = Date()
                try? await Task.sleep(for: .seconds(seconds))
                // A sleep can take longer than asked.
                return Double((filePlayer.phone?.received ?? 0) - before) / 4 / WebStream.shared.rate * seconds / Date().timeIntervalSince(began)
            }
            now(own)
            phoneListens(true)
            // The song starts over at another tempo just before, so the player takes a moment.
            let start = await sound(1.3)
            check(String(format: "a phone that joins hears the song soon, %.2f s in 1.3 seconds", start), start > 0.15)
            _ = await sound(0.7)
            let song = await sound(2)
            check(String(format: "and then without a gap, %.2f s in 2 seconds", song), abs(song - 2) < 0.1 && !phoneHearsMac && !phoneDeaf)
            // The song follows itself, after a seek close to its end.
            filePlayer.add([URL(fileURLWithPath: path)], next: true)
            _ = await wait(1) { false }
            filePlayer.seek(((try? AVAudioFile(forReading: URL(fileURLWithPath: path))).map { Double($0.length) / $0.processingFormat.sampleRate } ?? 0) - 3)
            _ = await sound(1.5)
            let across = await sound(3)
            check(String(format: "the next song plays from its start after a seek, %.2f s in 3 seconds", across), across > 2.6)
            setStems([.vocals])
            playSpeed(0.8)
            _ = await sound(1.5)
            let changed = await sound(2)
            check(String(format: "and its stems at a slower tempo, %.2f s in 2 seconds", changed), abs(changed - 2) < 0.1 && stemsInPlayer && gain(.vocals) == 0)
            resetAll()
            now(other)
            _ = await wait(2.5) { phoneDeaf }
            check("a phone keeps the song that it hears when another app plays too", !phoneDeaf && filePlayer.phone != nil)
            filePlayer.pause()
            _ = await wait(3) { phoneDeaf }
            check("another app's song sends the phone back to the Mac", phoneDeaf && !phoneHearsMac && remoteState().recordingDenied == true)
            now(own)
            check("the next song of Muskey Player plays on the phone", !phoneDeaf && filePlayer.phone != nil)
            phoneListens(false)
            check("the song plays on the Mac again", filePlayer.phone == nil && !phoneDeaf)
            now(other)
            phoneListens(true)
            _ = await wait(1) { false }
            now(own)
            _ = await wait(2) { false }
            check("a phone that opens a song over another app's doesn't ask", !phoneDeaf)
            phoneListens(false)
            now(other)
            phoneListens(true)
            _ = await wait(3) { phoneDeaf }
            check("a phone picked for another app's song asks", phoneDeaf && !phoneHearsMac, asked: undetermined ? 1 : 0)
            phoneListens(false)
            check("the page forgets it once the phone leaves", remoteState().recordingDenied == nil)

            // The whole way to the phone, over a connection as the web remote has it.
            now(own)
            filePlayer.toggle()
            WebStream.shared.onListening = { [weak self] on in MainActor.assumeIsolated { self?.phoneListens(on) } }
            if let phone = try? PhoneStandIn() {
                _ = await wait(3) { phoneListening }
                _ = await phone.listen(1)
                let plays = await phone.listen(2)
                check(String(format: "the sound arrives over a connection, %.2f s in 2 seconds, up to %.2f loud", plays.seconds, plays.peak), abs(plays.seconds - 2) < 0.15 && plays.peak > 0.05)
                filePlayer.pause()
                _ = await phone.listen(1)
                let paused = await phone.listen(1)
                check(String(format: "a pause sends silence, %.2f s in a second", paused.seconds), abs(paused.seconds - 1) < 0.15 && paused.peak == 0)
                phone.hangUp()
                _ = await wait(5) { !phoneListening }
                check("a phone that hangs up ends it", !phoneListening && filePlayer.phone == nil)
            } else {
                check("a phone connects", false)
            }
            exit(failures == 0 ? 0 : 1)
        }
    }
}
