import Foundation

// The contracts between the parts of the app. Each part is built and tested on its own against these protocols:
// the engine (Engine/), the Mac link (App/Mac/), lyrics and analysis (App/Lyrics/), CarPlay (CarPlay/) and the UI (App/UI/).
// `Services.live` wires the real implementations; `Services.mock` (App/Mocks) drives the UI in previews and UI tests.

/// State of the instrument separation of the song that plays.
enum StemsState: Equatable, Sendable {
    /// Nothing separated, and nothing asked for yet.
    case none
    /// Separation runs; `progress` is the part of the song that is ready, 0…1.
    case separating(progress: Double)
    /// Every instrument of the whole song is ready.
    case ready
    /// The models aren't downloaded, or separation failed.
    case failed(String)
}

/// How loud the output plays at the moment that is heard, which moves the waveform in time with the song.
struct OutputMeter: Equatable, Sendable {
    /// Loudness from 0 (−48 dBFS or quieter) to 1 (full scale), rising at once and falling over about 250 ms.
    var level: Float = 0
    /// From 0 to 1: jumps on a beat or a hit, by how much louder it is than the last half second of the song, then falls
    /// to a third every 120 ms.
    var pulse: Float = 0

    static let silent = OutputMeter()
}

/// Plays one song with key, tempo and instrument changes. Implemented in Engine/ with Rubber Band R3 and varispeed,
/// exactly like Muskey Player on the Mac: varispeed changes speed and pitch together, and Rubber Band corrects the
/// pitch by −12·log2(speed) semitones on top of the key shift.
@MainActor
protocol AudioEngine: AnyObject {
    /// Opens a local file. Returns its duration.
    func load(_ url: URL) async throws -> TimeInterval
    /// Opens a live AAC or PCM stream from the Mac (songs that only play there). Seeking is done by the Mac.
    func loadStream(_ url: URL, headers: [String: String]) async throws
    /// Fades out the stream that plays, before its Mac is asked for another song. `loadStream` then fades that one in, and
    /// `streamFailed` brings the old one back.
    func leaveStream() async
    func streamFailed()
    /// Switches from the stream to a downloaded copy of the same song at the same position, without a gap.
    func switchToFile(_ url: URL, at time: TimeInterval) async throws
    /// The file that plays right after the song that plays, with no gap between them, at its own key and speed. Nil
    /// drops it, and so does a load. `onAdvance` tells when the next song is heard.
    func queueNext(_ next: UpcomingSong?)
    /// The level gain of loudness normalization for the song that plays, linear.
    func setLevel(_ gain: Float)
    func play()
    func pause()
    /// A pause with no fade, for a song that is silent already, which then plays with no fade as well.
    func pauseAtOnce()
    func seek(to time: TimeInterval)
    var currentTime: TimeInterval { get }
    var duration: TimeInterval { get }
    var isPlaying: Bool { get }
    /// Key shift in semitones, −12…+12.
    func setSemitones(_ semitones: Double)
    /// Playback speed, 0.5…1.5.
    func setSpeed(_ speed: Double)
    /// Volume of each instrument, 0…1.5. Only applies once stems exist for the song.
    func setStemVolumes(_ volumes: [Stem: Float])
    /// Starts separating the current song's instruments (the first time any instrument changes).
    func separateStems()
    var stemsState: StemsState { get }
    /// Current level of each instrument, 0…1, for the volume rings.
    func stemLevel(_ stem: Stem) -> Float
    /// How loud the iPhone's output plays at the moment that is heard: a song of the iPhone or a Mac's sound that
    /// streams to it. Silent while the song plays on the Mac's speakers.
    var outputMeter: OutputMeter { get }
    /// Region loop. Nil clears it.
    func setLoop(_ range: ClosedRange<TimeInterval>?)
    /// Bars of the whole song for the waveform, 0…1 each.
    func waveform(bins: Int) async -> [Float]
    /// Bars of some instruments mixed at full volume, once stems exist, on the scale of the song's bars.
    func waveform(of instruments: [Stem], bins: Int) async -> [Float]
    /// The rewind effect of the Mac's karaoke start-over: a backspin to 0, then play.
    func rewindToStart()
    /// The moment that played when the instruments were first changed, once its stems are there and the song still
    /// plays as it was: the player fades out and starts again from it. Nil otherwise.
    var stemsArrivedAt: TimeInterval? { get }
    /// The output plays the stems, so a change of the instruments is heard.
    var stemsHeard: Bool { get }
    /// Where the song starts again with its stems once they arrived for the moment `asked`: a few seconds before the
    /// moment that plays, or earlier, where the separation stays ahead of the song until its end. Nil while the stems
    /// separated after `asked` would run out before the end of the song.
    func stemsRestart(from asked: TimeInterval) -> TimeInterval?
    /// While the song waits to start again with its stems: how much of the stems that the restart waits for are
    /// separated, from 0 to 1. Nil when nothing waits.
    var stemsWaitProgress: Double? { get }
    /// Volume of the whole output, 0…1, for the fade of From the start.
    func setOutputVolume(_ volume: Float)
    /// Uses stems that came from the Mac (the stems cache format of the Mac's StemsCache.swift) for the loaded song.
    func useStems(at url: URL)
    /// Uses the stems of the Mac's accurate separation (a stems file of version 2) for the loaded song. False, with
    /// nothing changed, when they can't be read or belong to another version of the song.
    func useAccurateStems(at url: URL) -> Bool
    /// The stems of the Mac's accurate separation that are heard in the song, in the order of the instruments row, while
    /// the song plays from them. Nil while it has the live stems or none.
    var accurateStems: [Stem]? { get }
    /// The loaded song's stems are on the iPhone, separated here before or copied from a Mac.
    func stemsOnDisk() async -> Bool
    /// The loaded song's file, which goes to a Mac that separates it.
    var songFile: URL? { get }
    /// The lowest and highest sung MIDI notes of the vocals, ignoring the outer 5%, once the stems exist (Voice range detection).
    func melodyRange() async -> (low: Double, high: Double)?
    /// Writes the loaded song with the current key, tempo and instrument volumes to an M4A file (Share).
    func render(to url: URL, progress: @Sendable @escaping (Double) -> Void) async throws
    /// Called on the main actor when the song reaches its end (not called while looping or repeating).
    var onEnd: (() -> Void)? { get set }
    /// The song queued with `queueNext` is heard: it is the engine's song from now on.
    var onAdvance: (() -> Void)? { get set }
    /// Called when anything above changes, so observers can refresh.
    var onChange: (() -> Void)? { get set }
}

extension AudioEngine {
    func leaveStream() async {}
    func streamFailed() {}
    func pauseAtOnce() { pause() }
}

/// Reads the key and tempo of a local file (Essentia, as the Mac's `KeyAnalyzer.read`).
protocol SongAnalyzer: Sendable {
    func analyze(_ url: URL) async -> (key: String?, bpm: Double?)
    /// The key and tempo with the loudness of the whole file, for Analyze.
    func facts(_ url: URL) async -> SongFacts
}

extension SongAnalyzer {
    func facts(_ url: URL) async -> SongFacts {
        let found = await analyze(url)
        return SongFacts(key: found.key, bpm: found.bpm)
    }
}

/// What Analyze finds in a song file.
struct SongFacts: Sendable, Equatable {
    var key: String?
    var bpm: Double?
    /// Integrated loudness in LUFS and the sample peak.
    var loudness: Double?
    var peak: Double?
    /// How the song sounds (`SongSound.text`).
    var sound: String?
}

/// One timed lyrics line.
enum LyricsState: Equatable, Sendable {
    case none
    case loading
    case ready(lines: [LyricLine], credit: String?, estimated: Bool)
    case unavailable
    /// No source has the song's lyrics, and a Mac's Whisper or the iPhone's speech transcriber writes them from the
    /// vocals: the fraction done, nil until it is known.
    case writing(Double?)
    /// Writing them failed on every device that tried.
    case writeFailed
}

/// Finds and times lyrics: LRCLIB, lrc.red, NetEase and AMLL at once, Apple's speech transcriber and the aligner.
protocol LyricsService: Sendable {
    func lyrics(for song: Song, audio: URL?) async -> LyricsState
    /// Times lyrics that `lyrics(for:audio:)` gave as estimated by ear, which takes from seconds to a minute, so the
    /// estimate shows meanwhile. Nil when they can't be timed better.
    func timed(for song: Song, audio: URL?) async -> LyricsState?
    /// Lyrics that wait to be timed by ear, for a Mac that times them. Nil when they don't wait.
    func untimed(for song: Song) -> UntimedLyrics?
    /// Times the lyrics by the lines that a Mac's lyrics timing model found in the vocals. Nil when it found too few.
    func timed(for song: Song, fitted: FittedLyrics) -> LyricsState?

    /// No source had the song's lyrics, and none were written by ear yet. False for an instrumental, and for a lookup
    /// that failed, which Retry asks again.
    func unwritten(for song: Song) -> Bool
    /// The iPhone has a speech model for the language that it guesses for the song.
    func canWrite(_ song: Song) async -> Bool
    /// Writes the lyrics by ear on the iPhone and keeps them: the lines, or `.unavailable` when nothing was sung. Nil
    /// when it failed.
    func write(for song: Song, audio: URL, progress: @escaping @Sendable (Double) -> Void) async -> LyricsState?
    /// Keeps the lines that a Mac's Whisper wrote: the lines, or `.unavailable` when nothing was sung.
    func written(for song: Song, lines: [LyricLine]) -> LyricsState
    /// Forgets that no source had the song, or that it is instrumental, so the sources are asked again.
    func forget(_ song: Song)
}

extension LyricsService {
    func timed(for song: Song, audio: URL?) async -> LyricsState? { nil }
    func untimed(for song: Song) -> UntimedLyrics? { nil }
    func timed(for song: Song, fitted: FittedLyrics) -> LyricsState? { nil }
    func unwritten(for song: Song) -> Bool { false }
    func canWrite(_ song: Song) async -> Bool { false }
    func write(for song: Song, audio: URL, progress: @escaping @Sendable (Double) -> Void) async -> LyricsState? { nil }
    func written(for song: Song, lines: [LyricLine]) -> LyricsState { .unavailable }
    func forget(_ song: Song) {}
}

/// The lines of lyrics that wait to be timed by ear, and the ways of timing them that were tried (`fit-vocals`,
/// `heard-song` and the others of `LyricsCache.Entry.timedBy`).
struct UntimedLyrics: Equatable, Sendable {
    var lines: [String]
    var tried: [String]
}

/// Where a Mac's lyrics timing model found lines in the vocals.
struct FittedLyrics: Decodable, Equatable, Sendable {
    /// The index of each line that was found, and the second at which its first word is sung.
    var lines: [Int]
    var starts: [Double]
    /// Lines with words to sing.
    var sung: Int
    /// Enough lines were found to time the others by.
    var usable: Bool

    var fitted: [Int: Double] { Dictionary(zip(lines, starts), uniquingKeysWith: { first, _ in first }) }
}

/// Separates whole songs into stems with the Core ML models, in the Mac's stems cache format.
protocol StemSeparator: Sendable {
    func cachedStems(for song: Song) -> URL?
    func separate(_ url: URL, song: Song, progress: @Sendable @escaping (Double) -> Void) async throws -> URL
}

/// A command for a song that plays on the Mac and streams to the iPhone: the Mac changes its sound, not the iPhone.
enum RemoteCommand: Sendable, Equatable {
    case play, pause, fromTheStart
    case seek(TimeInterval)
    case semitones(Int)
    case speed(Double)
    case volumes([Stem: Float])
    case loop(ClosedRange<TimeInterval>?)
}

/// Where a song that plays on the Mac is heard: the Mac's speakers, the iPhone through the stream, or an Apple TV that
/// plays it from the Mac while the iPhone is its remote (TVOutput.swift).
enum MacOutput: String, Codable, Sendable { case mac, iPhone, tv }

/// What kind of Mac a paired Mac is, as the Mac names it, for the symbol beside its name in Settings > Synced folder.
enum MacKind: String, Codable, Sendable {
    case laptop, imac, mini, studio, pro, desktop

    var symbol: String {
        switch self {
        case .laptop: "macbook"
        case .imac: "desktopcomputer"
        case .mini: "macmini"
        case .studio: "macstudio"
        case .pro: "macpro.gen3"
        case .desktop: "display"
        }
    }
}

/// A Replace picked in Settings > Synced folder after another folder or another Mac, kept until a run of it finishes,
/// so a sync that is cut short runs it again rather than merging the two folders.
struct SyncReplace: Codable, Equatable, Sendable {
    var macID: String
    /// The Mac's folder that becomes its Synced folder, by its path on the Mac, or nil when the Mac keeps its folder
    /// because another Mac was picked.
    var folder: String?
    var source: SyncSource
    var backup: Bool
    /// The Mac took the folder.
    var folderSet = false
    var backedUp = false
}

/// Why the last run of a Replace failed: its backup, or anything after it.
enum SyncReplaceFailure: Equatable, Sendable {
    case backup, failed
}

/// The size of a folder on a Mac, shown before a sync of it is confirmed.
struct SyncSize: Equatable, Sendable {
    var bytes: Int64
    var files: Int
    /// The files of the Mac that the Muskey folder doesn't have at the same path with the same size, which a sync would
    /// copy here. Nil when they weren't compared.
    var missingBytes: Int64?
    var missingFiles: Int?
}

/// A download from a Mac timed for a few seconds, right before a sync is confirmed.
struct SyncSpeed: Equatable, Sendable {
    var bytesPerSecond: Double
    /// Seconds before the first byte arrived, which each file of a sync waits too, on a connection of its own.
    var firstByte: Double
}

enum MacStatus: Equatable, Sendable {
    case connected
    case connecting
    case unreachable
    /// The Mac answers, but not to this pairing key: it was paired again with another iPhone or its key changed.
    case refused
}

/// Talks to paired Macs: songs of their folders, copies and streams, links, folder sync and stems.
@MainActor
protocol MacService: AnyObject {
    var macs: [MacInfo] { get }
    var current: MacInfo? { get set }
    func status(of mac: MacInfo) -> MacStatus
    /// Asks the Mac whether it answers now, also right after it didn't, and waits for its answer.
    func check(_ mac: MacInfo) async -> MacStatus
    /// Pairs from the URL in the Mac's QR code.
    func pair(with url: URL) async throws -> MacInfo
    func forget(_ mac: MacInfo)
    /// Songs of the current Mac's folders, with album and artist tags.
    func songs() async throws -> [Song]
    /// Copies a Mac song (and its cached stems, if the Mac has them) into the cache. Reports progress 0…1.
    func copy(_ song: Song, progress: @Sendable @escaping (Double) -> Void) async throws -> URL
    /// The stream URL and headers that play a Mac song or a Mac-only song on the iPhone.
    func stream(_ song: Song) async throws -> (url: URL, headers: [String: String])
    /// Seconds that a copy of `bytes` should take, from the speed of the last transfers.
    func estimatedSeconds(forBytes bytes: Int64) -> Double
    /// What a link holds, read by the Mac: a song, or the songs of a playlist or an album.
    func linkDetails(_ link: URL) async throws -> MacWire.LinkDetails
    /// Why the songs at `links` can't be played, asked by the Mac: the songs that `linkDetails` counted as unavailable,
    /// grouped by the site's reason.
    func linkReasons(_ links: [String]) async throws -> [UnavailableGroup]
    /// Sends a link to the Mac, which downloads it with yt-dlp and returns the file, tagged with `names` when given.
    func download(link: URL, names: MacWire.LinkNames?, progress: @Sendable @escaping (Double) -> Void) async throws -> URL
    /// Two-way sync of the Mac's Synced folder with the iPhone's Muskey folder, with `syncMac`. `manual` is for a sync
    /// that a person asked for, whose failure shows on the songs face even when the sync was small (SyncActivity).
    func sync(manual: Bool) async throws
    /// A sync runs, from a button or on its own.
    var syncing: Bool { get }
    /// Stops the sync that runs, from the songs face's pill. The files copied so far stay, and the next sync goes on
    /// from there.
    func stopSync()
    /// The Mac that the sync runs with, picked apart from `current` in Settings > Synced folder.
    var syncMac: MacInfo? { get }
    /// `syncMac` doesn't answer, and another Mac with the same library syncs in its place.
    var syncStandsIn: Bool { get }
    /// Both Macs' Synced folders hold one library, which another sync app keeps in step.
    func sharesLibrary(_ mac: MacInfo, with other: MacInfo) -> Bool
    /// Settings > Synced folder > Mac: the Mac that the next sync runs with, or nil for no sync.
    func setSyncMac(_ mac: MacInfo?)
    /// Settings' Delete on the Library on this iPhone row, before the songs are deleted: None is picked, a sync that
    /// runs stops, and what the last syncs left is forgotten. A Mac picked again later then copies its songs back, and
    /// never reads the songs missing here as deleted on this device.
    func forgetSync() async
    /// This iPhone or iPad answered whether its library syncs: it has a Mac to sync with, or None was picked. Each
    /// device answers for itself, and nothing syncs before it did.
    var syncDecided: Bool { get }
    /// A sync that stopped before removing many files, while its reminder shows.
    var syncStop: SyncStop? { get }
    /// The name of the Mac that the stopped sync ran with.
    var syncStopMac: String? { get }
    /// Runs the stopped sync again: `remove` removes the files that it named, otherwise they are copied back to the side
    /// that lacks them.
    func answerSyncStop(remove: Bool) async throws
    /// Puts the reminder of a stopped sync away, until a sync stops for other files.
    func dismissSyncStop()
    /// The kind of a Mac from its last answer, for its symbol, or nil from a Mac that doesn't name it.
    func kind(of mac: MacInfo) -> MacKind?
    /// The name of a Mac's Synced folder from its last answer: empty without one, nil when the Mac never said.
    func syncFolderName(of mac: MacInfo) -> String?
    /// The folders inside a folder of the Mac's home folder, or inside the home folder for nil, for the folder picker.
    func folders(at path: String?, on mac: MacInfo) async throws -> MacWire.Folders
    /// The size of the Mac's Synced folder, or of the folder at `folder` on the Mac, by its files' sizes. With `compare`,
    /// also the part that the Muskey folder doesn't have yet. Throws for a Mac too old to answer.
    func syncSize(of mac: MacInfo, folder: String?, compare: Bool) async throws -> SyncSize
    /// Times a download of about three seconds from the Mac. Throws for a Mac too old to answer.
    func measureSpeed(of mac: MacInfo) async throws -> SyncSpeed
    /// The Replace picked in Settings > Synced folder, until a run of it finishes.
    var syncReplace: SyncReplace? { get }
    /// A run of the Replace is going on.
    var replacing: Bool { get }
    /// Why the last run of the Replace failed, while its reminder shows.
    var syncReplaceFailure: SyncReplaceFailure? { get }
    /// Starts a Replace with `mac`, which becomes the Mac that the folder syncs with. `folder` becomes the Mac's Synced
    /// folder first (nil keeps the Mac's folder), and with `backup` the side that gets replaced is copied to a dated
    /// folder before anything changes.
    func replaceSync(with mac: MacInfo, folder: String?, from source: SyncSource, backup: Bool)
    /// Runs the Replace again after it failed.
    func retrySyncReplace()
    /// Puts the reminder of a failed Replace away. The Replace stays, and runs with the next sync.
    func dismissSyncReplaceFailure()
    /// Add Album: the Mac downloads every song of an album or a playlist into its synced folder, tagged and with the
    /// album's cover, and the folder sync brings them over. `progress` gets each status until the album is added.
    func addAlbum(link: URL, progress: @Sendable @escaping (AlbumStatus) -> Void) async throws -> AlbumStatus
    /// Follows an album that the Mac adds, by the status that the Mac gave when it started, until it is added.
    func watchAlbum(_ started: AlbumStatus, progress: @Sendable @escaping (AlbumStatus) -> Void) async throws -> AlbumStatus
    /// Keep or Delete of an album that the Mac adds, which then ends it.
    func endAlbum(_ id: String, keep: Bool) async throws
    /// The albums made from playlists that the Mac syncs, from the Mac whose Synced folder the Muskey folder syncs
    /// with. A Mac that didn't answer lately is asked only when the request `asks`.
    func playlists(asks: Bool) async throws -> PlaylistSyncList
    /// Sync on or off for an album, Sync Now, or the videos that the iPhone added. The answer is the Mac's list after it.
    func changePlaylists(_ request: PlaylistSyncRequest, asks: Bool) async throws -> PlaylistSyncList
    /// Sends the shelves and the hidden albums to the current Mac, which keeps the newer change of each album, and
    /// gives the Mac's lists after them. Throws for a Mac that doesn't answer or is too old to share them.
    func exchangeShelves(_ marks: ShelfMarks) async throws -> ShelfMarks
    /// Sends the presets to the current Mac, and takes back the list that both have after it.
    func exchangePresets(_ list: SongPresetList) async throws -> SongPresetList
    /// The painted covers of the presets: which ones the Mac has, one of them, one sent to it, and one that it paints.
    func presetArt() async throws -> PresetArt.Listing
    /// How well songs fit the presets by their names, as Gemini answered the Mac.
    func presetNames() async throws -> NameMatches.Listing
    func presetArt(_ id: String) async throws -> Data
    func sendPresetArt(_ id: String, _ picture: Data) async throws
    func paintPreset(_ preset: SongPreset) async throws -> SongPreset.Art
    /// How the current Mac's songs sound, by their paths there. Throws when nothing changed since `version`, or for a Mac too
    /// old to know.
    func sounds(since version: String?) async throws -> SongSounds.MacSounds
    /// The Mac has the song analysis model. Nil from a Mac that doesn't answer or that can't measure songs.
    func soundModel(of mac: MacInfo) -> Bool?
    /// The current Mac answers, and measures how this song sounds when it is asked for its key.
    func measures(_ song: Song) -> Bool
    /// Analyze over the library of a Mac: `start`, `stop`, or nil to ask how far it got.
    func analyzeLibrary(_ action: String?, on mac: MacInfo) async throws -> MacWire.Analyze
    /// Has the Mac write the timing of the lyrics into the tags of one of its songs. Throws for a Mac that doesn't
    /// answer or is too old to keep it.
    func keep(_ timing: LyricsTiming, of song: Song) async throws
    /// Analyze: the key and tempo that the Mac knows for one of its songs, or that a short listen on the Mac finds now.
    func key(of song: Song) async throws -> SongFacts
    /// Where songs that play on the Mac are heard.
    var output: MacOutput { get set }
    /// Sends a change to the Mac while a song streams from it.
    func send(_ command: RemoteCommand) async
    /// The song that the Mac plays from another app (Spotify, Music), which can only stream.
    func nowPlaying() async -> Song?
    /// Bars of the song that streams from the Mac, for the waveform while the iPhone has no file of it, 0…1 each and
    /// -1 for a moment that the Mac hasn't heard yet. Nil while the Mac has none of the song.
    func streamWaveform() async -> [Float]?
    /// Cover art of a Mac song's album.
    func cover(for song: Song) async throws -> Data?
    /// Copies the stems that the Mac already separated for a song, if it has them.
    func stems(for song: Song) async -> URL?
    /// Keeps the cached copy of a Mac song on the iPhone (swipe left), so it never expires from the cache.
    func keep(_ song: Song) async throws
    func isKept(_ song: Song) -> Bool
    /// The cached copy of a Mac song, if it was copied before.
    func cachedFile(for song: Song) -> URL?
    /// The folder of a Mac's last listing that is also its Synced folder: empty when none is, nil when the Mac doesn't
    /// say, as an older Mac doesn't.
    func syncedRoot(of macID: String) -> String?
    /// Delete: `mac`, or the current Mac for nil, moves its songs among `songs` to its Trash, and the files of its
    /// Synced folder at the paths of the iPhone songs among them. Gives the paths that the Mac moved or had no file at.
    func trash(_ songs: [Song], on mac: MacInfo?) async throws -> [String]
    /// Remove on a folder: the current Mac stops listing the songs of one of its folders, by its name in the listing.
    /// No file is deleted.
    func unshare(root: String) async throws
    /// Asks the current Mac for its Noiseblend integration again, for Settings, and the iPhone's copy in
    /// `OnlineLinks.allowedKey` takes its answer. Nothing changes without a Mac, or while it doesn't answer.
    func refreshOnlineLookup() async
    /// The switch in Settings: turns the current Mac's Noiseblend integration on or off, and the iPhone's copy takes the
    /// Mac's answer. Without a Mac, only the iPhone's copy changes.
    func setOnlineLookup(_ on: Bool) async throws
    /// The paired Mac that measures the instruments of a recording's windows now (it answers and has the models), the
    /// fastest of them. Nil without one.
    func instrumentsMac() -> MacInfo?
    /// The level of each instrument in each window of a file of windows, each `window` seconds long, which `mac`
    /// separates one window at a time. `progress` goes from 0 to 1 over the upload and the separation.
    func instruments(_ file: URL, window: Double, on mac: MacInfo, progress: @escaping @MainActor (Double) -> Void) async throws -> [[Float]]
    var onChange: (() -> Void)? { get set }
}

extension MacService {
    /// A sync that runs on its own, after a change or on a schedule.
    func sync() async throws {
        try await sync(manual: false)
    }

    func instrumentsMac() -> MacInfo? { nil }

    func exchangeShelves(_ marks: ShelfMarks) async throws -> ShelfMarks { throw MacLink.Failure.noMac }
    func exchangePresets(_ list: SongPresetList) async throws -> SongPresetList { throw MacLink.Failure.noMac }
    func presetArt() async throws -> PresetArt.Listing { throw MacLink.Failure.noMac }
    func presetNames() async throws -> NameMatches.Listing { throw MacLink.Failure.noMac }
    func presetArt(_ id: String) async throws -> Data { throw MacLink.Failure.noMac }
    func sendPresetArt(_ id: String, _ picture: Data) async throws { throw MacLink.Failure.noMac }
    func paintPreset(_ preset: SongPreset) async throws -> SongPreset.Art { throw MacLink.Failure.noMac }
    func sounds(since version: String?) async throws -> SongSounds.MacSounds { throw MacLink.Failure.noMac }
    func soundModel(of mac: MacInfo) -> Bool? { nil }
    func measures(_ song: Song) -> Bool { false }
    func analyzeLibrary(_ action: String?, on mac: MacInfo) async throws -> MacWire.Analyze { throw MacLink.Failure.noMac }
    func keep(_ timing: LyricsTiming, of song: Song) async throws { throw MacLink.Failure.noMac }

    func instruments(_ file: URL, window: Double, on mac: MacInfo, progress: @escaping @MainActor (Double) -> Void) async throws -> [[Float]] {
        throw MacLink.Failure.noMac
    }

    func download(link: URL, progress: @Sendable @escaping (Double) -> Void) async throws -> URL {
        try await download(link: link, names: nil, progress: progress)
    }

    /// The paired Mac with this id.
    func mac(id: String?) -> MacInfo? { macs.first { $0.id == id } }
}

/// The downloadable Core ML models.
enum ModelKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case instruments, lyricsTiming, winds, notes, sound
    var id: String { rawValue }
    var name: String {
        switch self {
        case .instruments: "Instrument separation"
        case .lyricsTiming: "Lyrics timing"
        case .winds: "Wind instruments"
        case .notes: "Note transcription"
        case .sound: "Song analysis"
        }
    }

    /// Download size in bytes, of the files that the Mac downloads too.
    var size: Int64 {
        switch self {
        case .instruments: 328_096_464
        case .lyricsTiming: 289_322_828
        case .winds: 82_776_494
        case .notes: 33_437_377
        case .sound: 25_781_845
        }
    }
}

/// Downloads, finds and removes the models (the Mac's ModelDownload.swift, from the same hosted files).
@MainActor
protocol ModelStore: AnyObject {
    /// Folder or file of a downloaded model, nil when it isn't downloaded.
    func url(of model: ModelKind) -> URL?
    /// The downloaded model came from an earlier hosted file. It still works, and a download replaces it.
    func outdated(_ model: ModelKind) -> Bool
    /// Progress 0…1 of the models that download now.
    var downloading: [ModelKind: Double] { get }
    func download(_ model: ModelKind) async throws
    func remove(_ model: ModelKind)
    var onChange: (() -> Void)? { get set }
}

/// One transcribed note.
struct Note: Hashable, Codable, Sendable {
    /// MIDI pitch.
    var pitch: Int
    var start: TimeInterval
    var duration: TimeInterval
    var velocity: Float
}

/// Transcribes the notes of one instrument (Dettato in Core ML, as on the Mac).
/// Why Transcribe can't start yet: something it needs isn't on the iPhone.
enum NotesError: Error, Equatable {
    /// The Notes model isn't downloaded.
    case modelMissing
    /// The instrument isn't separated for the part of the song that Transcribe hears.
    case notSeparated
}

protocol NotesTranscriber: Sendable {
    func transcribe(_ audio: URL, stem: Stem?, range: ClosedRange<TimeInterval>?, progress: @Sendable @escaping (Double) -> Void) async throws -> [Note]
}

/// Records from the microphone into the Muskey folder's Recordings, and finds the key of what was recorded.
@MainActor
protocol MicRecorder: AnyObject {
    var isRecording: Bool { get }
    var elapsed: TimeInterval { get }
    /// Input level 0…1, for a meter.
    var level: Float { get }
    func start() throws
    /// Stops and returns the recorded file in Muskey/Recordings.
    func stop() async throws -> URL
}

/// A song that follows the one that plays with no gap.
struct UpcomingSong: Equatable {
    var url: URL
    var songID: String
    var semitones: Double
    var speed: Double
    /// The level gain of loudness normalization, linear.
    var gain: Float = 1
}

extension AudioEngine {
    /// An engine without loudness normalization plays every song as it is.
    func setLevel(_ gain: Float) {}

    /// An engine that can't follow one song with another ends the song, and the player opens the next one.
    func queueNext(_ next: UpcomingSong?) {}
    var onAdvance: (() -> Void)? {
        get { nil }
        set {}
    }
    var stemsArrivedAt: TimeInterval? { nil }
    var stemsHeard: Bool { stemsState == .ready }
    var accurateStems: [Stem]? { nil }
    func useAccurateStems(at url: URL) -> Bool {
        useStems(at: url)
        return true
    }
}
