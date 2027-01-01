import AppKit
import os

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "WebRemote")

/// The notes of a song as the sheet in a browser reads them: a transcription and the artist for the line under its title.
struct WebNotes: Encodable {
    let title: String
    let stem: String
    let key: String?
    let bpm: Double
    let duration: Double
    let beats: [Double]
    let notes: [TranscribedNote]
    let artist: String?

    init(fixture: NotesFixture, artist: String?) {
        title = fixture.title
        stem = fixture.stem
        key = fixture.key
        bpm = fixture.bpm
        duration = fixture.duration
        beats = fixture.beats
        notes = fixture.notes
        self.artist = artist
    }
}

/// The web remote: a page that a paired phone or computer opens to pick a song of Recents, play it on the Mac with a
/// change of key, tempo or instruments, hear that change in the browser, and read its notes. The page asks Muskey for
/// the same plays and jobs as the `muskey` tool, through `CLIService`.
///
/// Pairing is a link with a random key, which sets a cookie on the device that opens it. A request that changes
/// anything also needs the page's own origin, and the Host of every request must be one of the Mac's addresses, so a
/// web page elsewhere can't reach the remote through a DNS name that points here. A song is named by an ID from
/// Recents, never by a path.
@MainActor final class WebRemote {
    static let shared = WebRemote()

    /// The songs of Recents with what Muskey knows of them, the newest first. Set by the app.
    var recents: () async -> [QueueItem] = { [] }
    /// The HUD's song and key, the cover of the song that plays, and the switch for the Mac's sound. Set by the app.
    var state: () -> State? = { nil }
    var nowCover: () -> NSImage? = { nil }
    var mute: (Bool) -> Void = { _ in }
    /// Plays or pauses the song that plays on the Mac, or moves it, as the HUD's Space and arrow keys do.
    /// Both answer why the Mac did nothing, for the page to show, or nil.
    var transport: (WebTransport) -> String? = { _ in nil }
    /// A change of the region loop from the phone.
    var loop: (WebLoop) -> String? = { _ in nil }
    /// A long press on the phone's record: what Muskey Player plays is shuffled from the song that plays, which plays
    /// on. Answers why nothing was shuffled, or nil.
    var shuffle: () -> String? = { nil }
    /// Plays a preset by its id, and gives the reason when it can't.
    var playPreset: ((String) -> String?)?
    /// Likes or dislikes the song that plays in its preset, or takes that back, and gives the reason when it can't.
    var judge: (SongPreset.Verdict.Kind) -> String? = { _ in "Muskey is closing" }
    /// Sets an instrument's volume, from 0 to 1.5, as a scroll over its circle does in the HUD.
    var volume: (Stem, Double) -> Void = { _, _ in }
    /// The phone changes the instruments, before the change itself: the steps back of their stems fade.
    var phoneStems: () -> Void = {}
    /// Double time or half time in the phone's tempo menu doubles or halves the tempo shown for the song that plays.
    /// Answers the tempo shown from then on, or nil without a tempo.
    var scaleBPM: (Bool) -> Double? = { _ in nil }
    /// The file that Muskey Player plays, which Run More Accurate Stem Separation on the page separates. Set by the app.
    var playingFile: () -> String? = { nil }
    /// The waveform of the song that plays, as the HUD draws it.
    var waveform: () -> SongWaveform? = { nil }
    /// The waveform of the file that Muskey Player plays, read for a phone while the HUD keeps none, with its waveform
    /// turned off. Set by the app.
    var fileWaveform: () async -> SongWaveform? = { nil }
    /// The instruments whose rows of levels the phone gets, from the rows of the waveform's stems.
    var waveLanes: (SongWaveform) -> [Stem] = { _ in [] }
    /// The phone shows the song that plays, where a tap on an instrument can come at any moment.
    var songShown: () -> Void = {}
    /// Record, Stop and Cancel from the phone, and the changes of a recording. Answers why the Mac did nothing, or nil.
    var mic: (WebMic) -> String? = { _ in nil }
    /// The key, tempo and melody range that Muskey remembers for each song, by title, artist and album. Set by the app.
    var known: ([[String?]]) -> [KnownSong?] = { $0.map { _ in nil } }
    /// Keeps a melody range read from a song's vocals next to its key, with the key of a short listen for a song
    /// without one. Set by the app.
    var storeMelody: ([String?], Double, Double, DetectedKey?) -> Void = { _, _, _, _ in }
    /// The song that Save Song renders or records, with the part done and, for a recording of a song from another
    /// player, the time left (`2:31 left`). Set by the app.
    var saving: () -> (name: String, progress: Double?, left: String?)? = { nil }
    /// Cancel on the HUD while a song is saved: nothing is written.
    var cancelSave: () -> Void = {}
    /// The recording that a phone's microphone feeds, with the token of the phone that started it, for the web server's
    /// threads.
    nonisolated static let phoneRecorder = OSAllocatedUnfairLock<MicRecorder?>(initialState: nil)
    nonisolated static let phoneToken = OSAllocatedUnfairLock<String?>(initialState: nil)
    private var pageLines: [Date] = []

    /// A line from the page, at most 30 a minute and 400 characters each. The page says what failed at the error level,
    /// so that macOS keeps it on disk, and reports how the stream plays at the debug level.
    func pageLog(_ text: String, level: String?) {
        let now = Date()
        pageLines = pageLines.filter { now.timeIntervalSince($0) < 60 }
        guard pageLines.count < 30 else { return }
        pageLines.append(now)
        let line = String(text.replacingOccurrences(of: "\n", with: " ").prefix(400))
        switch level {
        case "debug": log.debug("remote page: \(line, privacy: .public)")
        case "info": log.info("remote page: \(line, privacy: .public)")
        default: log.error("remote page: \(line, privacy: .public)")
        }
    }

    /// What the remote shows of the song that plays on the Mac.
    struct State: Encodable {
        var title: String?
        var artist: String?
        /// The player, like Spotify or Muskey.
        var app: String?
        var playing: Bool
        /// Muskey listens for the key now.
        var listening: Bool
        /// The key that the song was found in, like `Em`, and the change.
        var key: String?
        var shift: Int
        var relative: Bool
        var bpm: Double?
        var speed: Double
        var cover: Bool
        /// The Mac's sound output is muted. Nil without an output device.
        var muted: Bool?
        /// Settings > HUD shows the keys in both modes.
        var relativeKeys: Bool
        /// The file that Muskey plays, left out of the answer.
        var file: String?
        /// The song of Recents that Muskey plays, by its ID.
        var song: String?
        /// Seconds into the song, and its length, when the player gives them.
        var position: Double?
        var duration: Double?
        /// The player takes seeks now.
        var seekable: Bool
        /// The Mac's name, from Settings > General > Sharing.
        var mac: String
        /// The instruments that don't play, by their names in lowercase.
        var mutedStems: [String] = []
        /// The volumes of the instruments that don't play at 100%, by their names in lowercase, from 0 to 1.5.
        var stemVolumes: [String: Double] = [:]
        /// The instruments that the HUD shows while the song in Muskey Player plays from the stems of the accurate
        /// separation, by their names in lowercase, like `acoustic guitar`. Nil while the live stems play.
        var stems: [String]?
        /// How far the Mac separated the song that plays, from 0 to 1, while it separates it. Nil otherwise.
        var separating: Double?
        /// Muskey Player has a song after or before the one that plays in its list. Nil for another player, whose list
        /// isn't known.
        var hasNext: Bool?
        var hasPrevious: Bool?
        /// Phones that hear the Mac's output.
        var listeners = 0
        /// Another app plays the song, and Muskey isn't allowed to record that app, so a phone that listens can't play it.
        var recordingDenied: Bool?
        /// The region loop: its start, and its end once it is set.
        var loop: Loop?
        /// A recording from a microphone of the Mac or of a phone, while it records.
        var mic: Mic?
        /// The parts of the recording that plays, when the song is a recording.
        var recording: Recording?
        /// Changes whenever the waveform has more of the song, so the page fetches it again only then.
        var wave: Int?
        /// Where the song comes from, for the badge and the ring on the phone's cover: `spotify` or `youtube` for a link
        /// of those sites, `link` for another site, `file` for a file in Muskey Player, `app` for another player on the
        /// Mac, named by `sourceApp`, its bundle ID.
        var source: String?
        var sourceApp: String?
        /// The times that the Mac's output stepped back in the song with a backspin, and the seconds since the last one,
        /// for the phone's record to spin back when the phone plays it.
        var rewinds = 0
        var rewindAgo: Double?
        /// The song steps back soon: stems or lyrics are prepared while it plays, and the phone asks more often.
        var rewindSoon = false
        /// Lock Key, Lock Tempo and Lock Instruments: the next songs get the key, the tempo or the instruments of this one.
        var keepKey = false
        var keepTempo = false
        var keepInstruments = false
        /// The album of the song, which Open in searches for.
        var album: String? = nil
        /// The preset whose queue Muskey Player plays, by its id.
        var preset: String? = nil
        /// Like and Dislike work on the song that plays, and what was said about it: `liked` or `excluded`.
        var judges: Bool? = nil
        var verdict: String? = nil

        struct Loop: Encodable {
            let start: Double
            let end: Double?
        }

        /// What the HUD shows while a microphone records.
        struct Mic: Encodable {
            /// `mac` or `phone`.
            let source: String
            let device: String
            /// The microphone picked in Settings that isn't there, while `device` records in its place.
            let tried: String?
            let seconds: Double
            /// The level of the last moment in dBFS.
            let level: Double
            /// What the classifier heard last: music, speech, noise or silence.
            let heard: String?
            let key: String?
            let heardMusic: Bool
            let finishing: Bool
            let failed: Bool
            /// Nothing is recorded until it resumes.
            let paused: Bool
            let sensitivity: Sensitivity
            /// Where the sound heard last sits on each sensitivity bar, from 0 to 1.
            let marks: [String: Double]
            let parts: Parts
        }

        /// The parts of a recording in the order they come: music used for the key, or a run of one kind left out.
        struct Parts: Encodable {
            let duration: Double
            /// [start, end, kind, used] each, with kind music, speech, noise or silence and used 1 or 0.
            let pieces: [[PartValue]]
            /// The level of each quarter second, from 0 (−60 dBFS or less) to 255 (0 dBFS), in base64.
            let levels: String
            /// While recording: the seconds that the classifier has heard, after which the parts aren't known yet.
            var scored: Double? = nil
        }

        enum PartValue: Encodable {
            case number(Double)
            case text(String)

            func encode(to encoder: Encoder) throws {
                var container = encoder.singleValueContainer()
                switch self {
                case let .number(value): try container.encode(value)
                case let .text(value): try container.encode(value)
                }
            }
        }

        struct Sensitivity: Encodable {
            let silence: Double
            let noise: Double
            let speech: Double
        }

        /// A recording that plays in Muskey Player.
        struct Recording: Encodable {
            let sensitivity: Sensitivity
            let parts: Parts
        }

        /// Every field but `file`. The self-test fails when a new field is missing here, since the page would never get it.
        enum CodingKeys: CodingKey, CaseIterable {
            case title, artist, app, playing, listening, key, shift, relative, bpm, speed, cover, muted, relativeKeys, song, position, duration,
                 seekable, mac, mutedStems, stemVolumes, stems, separating, hasNext, hasPrevious, listeners, loop, mic, recording, wave, source, sourceApp, rewinds, rewindAgo, rewindSoon,
                 keepKey, keepTempo, keepInstruments, recordingDenied, album, preset, judges, verdict
        }

        /// The fields that no answer has, though they aren't left out on purpose.
        static var unsent: [String] {
            let state = State(playing: false, listening: false, shift: 0, relative: false, speed: 1, cover: false, relativeKeys: false, seekable: false, mac: "")
            let sent = Set(CodingKeys.allCases.map(\.stringValue) + ["file"])
            return Mirror(reflecting: state).children.compactMap(\.label).filter { !sent.contains($0) }
        }
    }

    /// The symbols of the HUD that the page draws, which are the only ones that it can ask for.
    nonisolated static let symbols: Set<String> = [
        "music.mic", "metronome.fill", "hifispeaker.fill", "guitars.fill", "pianokeys", "music.quarternote.3", "wind", "headphones",
        "chevron.left", "chevron.right", "chevron.down", "play.fill", "pause.fill", "macbook", "speaker.wave.2.fill", "speaker.slash.fill",
        "waveform", "music.note.list", "arrow.clockwise", "xmark", "music.note", "ear", "minus", "plus", "gobackward.5", "goforward.5", "iphone", "desktopcomputer",
        "repeat", "checkmark", "exclamationmark.triangle.fill", "square.and.arrow.down", "arrow.down.app", "square.and.arrow.up", "folder", "gearshape", "arrow.counterclockwise",
        "mic.fill", "stop.fill", "trash", "speaker.slash.fill", "aqi.medium", "text.bubble.fill", "record.circle",
        "backward.fill", "forward.fill", "backward.end", "forward.end", "repeat.1", "hand.tap", "lock.fill", "lock.open",
        "magnifyingglass", "person.fill", "square.stack", "square.stack.fill", "arrow.up.right", "line.3.horizontal", "photo", "photo.stack", "square.dashed",
        // The features of Noiseblend integration in Settings.
        "metronome", "tag", "calendar", "guitars", "person.2", "arrow.up.right.square", "person.crop.square",
        // The wand of the tag editor that cleans up titles and artists, and the arrow that puts back what it replaced.
        "wand.and.sparkles", "arrow.uturn.backward",
        // The key's menu on the ring.
        "arrow.up", "arrow.down", "arrow.left.arrow.right",
        // Sync from YouTube Playlist, and its row in the card of the Mac's long operations, with Keep in the Stop menu.
        "arrow.triangle.2.circlepath", "tray.and.arrow.down",
        // The finer stems of the accurate separation, as the iPhone app draws them.
        "pianokeys.inverse", "tuningfork", "bell.fill", "sparkles",
        // The speaker of an Apple TV and its volume.
        "appletv", "hifispeaker", "speaker.wave.2",
        // The Shuffling glyph of the record's long press.
        "shuffle",
        // Like and Dislike while a preset plays.
        "hand.thumbsup", "hand.thumbsup.fill", "hand.thumbsdown", "hand.thumbsdown.fill",
        // The count of a pasted list's unavailable songs, which opens the reasons for them.
        "info.circle",
    ]

    /// The instruments that the page may name: the live stems and the finer stems of the accurate separation, which
    /// the HUD shows while the song in Muskey Player plays from them.
    nonisolated static let stemNames = Set(Stem.allCases.map { $0.name.lowercased() })

    /// The icon of a running app, 96 pixels square. Only running apps, so the page can't ask what else is installed.
    @MainActor static func appIconPNG(_ bundleID: String) -> Data? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first, let icon = app.icon,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 96, pixelsHigh: 96, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        icon.draw(in: NSRect(x: 0, y: 0, width: 96, height: 96))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    /// A symbol as a black PNG at three times its point size, which the page uses as a mask to colour it.
    func symbolPNG(_ name: String) -> Data? {
        guard Self.symbols.contains(name),
              let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                  .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 60, weight: .semibold))
        else { return nil }
        let size = symbol.size
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width.rounded(.up)), pixelsHigh: Int(size.height.rounded(.up)),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        symbol.draw(in: NSRect(origin: .zero, size: size))
        NSColor.black.set()
        NSRect(origin: .zero, size: size).fill(using: .sourceAtop)
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    nonisolated static var enabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    /// Starts the server when the remote is on, and stops it when nothing else needs it.
    func update() {
        WebUploads.target = Self.uploadTarget
        Task.detached(priority: .background) { Self.removeOldUploads() }
        guard Self.enabled else {
            WebStream.shared.closeAll()
            WebBonjour.shared.update(on: false)
            return WebLinks.shared.stopIfIdle()
        }
        if Self.storedKey == nil { reset() }
        WebSync.deviceID = Self.macID
        WebLinks.shared.start()
        WebBonjour.shared.update(on: true)
    }

    /// Songs sent from a phone, each in a folder named by a random token, kept like the songs downloaded from links.
    nonisolated static let uploads = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "Muskey/Uploads")

    /// Songs sent from a phone are deleted after a week.
    nonisolated static func removeOldUploads() {
        let fm = FileManager.default
        let weekAgo = Date().addingTimeInterval(-7 * 24 * 3600)
        for folder in (try? fm.contentsOfDirectory(at: uploads, includingPropertiesForKeys: [.creationDateKey])) ?? [] {
            let created = (try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            if created < weekAgo { try? fm.removeItem(at: folder) }
        }
    }

    /// The file that the body of `POST /api/upload` goes to, for a paired phone of the remote's own page. The checks
    /// run on the headers alone, before any of the body is read.
    nonisolated static func uploadTarget(method: String, path: String, headers: [String: String], length: Int, secure: Bool) -> URL? {
        // A file of the Synced folder from the iPhone app, which sends the key in a header instead of a cookie.
        if method == "PUT", path == "/api/sync/file", enabled, let key = storedKey, WebSync.folder != nil,
           let host = host(headers["host"])?.lowercased(), WebAddresses.allowedHosts().contains(host), same(headers[appKeyHeader] ?? "", key)
        {
            let folder = uploads.appending(path: randomHex())
            guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
            return folder.appending(path: "sync-upload")
        }
        // A song of the iPhone that the Mac separates for it, kept out of the library and never played.
        if method == "PUT", path == "/api/separate/upload", enabled, let key = storedKey, separationHash(headers["x-content-hash"]) != nil,
           let host = host(headers["host"])?.lowercased(), WebAddresses.allowedHosts().contains(host), same(headers[appKeyHeader] ?? "", key)
        {
            let folder = uploads.appending(path: randomHex())
            guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
            return folder.appending(path: "separate-upload")
        }
        guard method == "POST", path == "/api/upload", enabled, let key = storedKey,
              let host = host(headers["host"])?.lowercased(), WebAddresses.allowedHosts().contains(host),
              same(cookieValue(headers) ?? "", key),
              let origin = headers["origin"], origin == WebAddresses.origin(host: headers["host"], secure: secure)
        else { return nil }
        let folder = uploads.appending(path: randomHex())
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
        return folder.appending(path: songName(headers["x-file-name"]))
    }

    /// The name that a phone sent for a song, as a file name that the Mac can write.
    nonisolated static func songName(_ sent: String?) -> String {
        let sent = (sent?.removingPercentEncoding ?? "song") as NSString
        var name = String(sent.lastPathComponent.filter { !"/:\\\0".contains($0) }.prefix(180))
        // A file name holds 255 bytes, which 180 letters of Cyrillic or Chinese pass.
        while name.utf8.count > 200 { name = String(name.dropFirst()) }
        if name.isEmpty || name.hasPrefix(".") { name = "song" + name }
        if !SongName.mediaExtensions.contains((name as NSString).pathExtension.lowercased()) { name += ".m4a" }
        return name
    }

    /// The content hash of a song that the iPhone asks the Mac to separate, as the iPhone app's ContentHash writes it.
    nonisolated static func separationHash(_ text: String?) -> String? {
        guard let text = text?.lowercased(), text.count == 32, text.allSatisfy(\.isHexDigit) else { return nil }
        return text
    }

    /// The song with this hash that the iPhone sent for a separation, in a folder named by the hash, so the stems that
    /// the Mac separated from it are found again when the iPhone asks for the same song.
    nonisolated static func separationUpload(_ hash: String) -> URL? {
        let folder = uploads.appending(path: "separate-\(hash)")
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return files.first { !$0.hasPrefix(".") }.map { folder.appending(path: $0) }
    }

    /// Keeps a song that the iPhone sent for a separation under its hash, in place of an older copy.
    nonisolated static func keepSeparationUpload(_ file: URL, hash: String, name: String) throws -> URL {
        let fm = FileManager.default
        let folder = uploads.appending(path: "separate-\(hash)")
        try? fm.removeItem(at: folder)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appending(path: name)
        try fm.moveItem(at: file, to: target)
        try? fm.removeItem(at: file.deletingLastPathComponent())
        return target
    }

    /// A new pairing key: the devices that opened the old link lose the remote.
    func reset() {
        UserDefaults.standard.set(Self.randomHex(), forKey: Self.pairKey)
        // A phone that listens holds one request with no end, which the new key would never be checked against.
        WebStream.shared.closeAll()
    }

    /// The link that pairs a device, at the address that reaches the furthest.
    var pairingLink: String? {
        // Settings can ask before `update` ran for the toggle that turned the remote on.
        if Self.storedKey == nil { reset() }
        guard let base = WebLinks.base, let key = Self.storedKey else { return nil }
        return "\(base)/pair/\(key)" + Self.pairingQuery
    }

    // MARK: Requests

    private nonisolated static let enabledKey = "webRemote"
    private nonisolated static let pairKey = "webRemoteKey"
    private nonisolated static let cookie = "muskey"
    /// The header that the iPhone app sends the pairing key in.
    nonisolated static let appKeyHeader = "x-muskey-key"

    nonisolated static var storedKey: String? { UserDefaults.standard.string(forKey: pairKey) }

    nonisolated static func randomHex() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// Compares every character, so the time of an answer doesn't tell how much of a key was right.
    nonisolated private static func same(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        return zip(x, y).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    /// The host of a Host header, without its port and brackets.
    nonisolated private static func host(_ header: String?) -> String? {
        guard let header else { return nil }
        if header.hasPrefix("["), let end = header.firstIndex(of: "]") { return String(header[header.index(after: header.startIndex) ..< end]) }
        return header.split(separator: ":").first.map(String.init)
    }

    nonisolated private static func cookieValue(_ request: WebRequest) -> String? {
        cookieValue(request.headers)
    }

    nonisolated private static func cookieValue(_ headers: [String: String]) -> String? {
        for part in (headers["cookie"] ?? "").split(separator: ";") {
            let pair = part.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
            if pair.count == 2, pair[0] == cookie { return String(pair[1]) }
        }
        return nil
    }

    nonisolated static func handle(_ request: WebRequest) async -> WebResponse {
        guard enabled, let key = storedKey else { return .notFound }
        // DNS names are compared in lowercase, since a browser may keep the capitals of a name like Studio-Mac.local.
        guard let host = host(request.headers["host"])?.lowercased(), WebAddresses.allowedHosts().contains(host) else {
            // The iPhone app reads these words to tell an address it should skip from a key that the Mac doesn't know.
            return .text("Unknown host", status: 403)
        }
        let parts = request.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if let response = appRoute(request, parts: parts, key: key) { return response }

        if parts.count == 2, parts[0] == "pair" {
            // A link with an old key, like the one that an installed web app starts on after Reset Link, asks for the
            // new link instead of answering that nothing is there.
            guard request.method == "GET" else { return .notFound }
            guard same(parts[1], key) else { return page("pair") }
            return WebResponse(status: 303, headers: [
                ("Location", "/"), ("Cache-Control", "no-store"),
                ("Set-Cookie", "\(cookie)=\(key); Path=/; Max-Age=31536000; HttpOnly; SameSite=Lax" + (request.secure ? "; Secure" : "")),
            ])
        }
        // The iPhone app sends the key in a header. A page on another site can't send that header without asking first,
        // which nothing here answers, so the origin isn't checked for it.
        let app = same(request.headers[appKeyHeader] ?? "", key)
        let paired = app || same(cookieValue(request) ?? "", key)
        if parts.isEmpty, request.method == "GET" || request.method == "HEAD" {
            guard paired else { return page("pair") }
            // Phones paired by the first builds hold a Strict cookie, which Safari leaves out when the page opens from a
            // QR code or another app, so the cookie is set again as Lax.
            var response = page("remote")
            // Paired over HTTPS, the key is never sent on a plain connection to the same name.
            response.headers.append(("Set-Cookie", "\(cookie)=\(key); Path=/; Max-Age=31536000; HttpOnly; SameSite=Lax" + (request.secure ? "; Secure" : "")))
            return response
        }
        guard paired else { return .text("This device isn't paired", status: 403) }
        if !app, request.method != "GET", request.method != "HEAD" {
            guard let origin = request.headers["origin"], origin == request.ownOrigin else {
                return .text("Wrong origin", status: 403)
            }
        }
        // The Synced folder is the iPhone app's alone, which holds the key itself, as for deleting songs. A browser that
        // paired never reads or changes it, so an HTML file in that folder never opens at the remote's address either.
        if parts.count >= 2, parts[0] == "api", parts[1] == "sync", !app {
            return .text("The Synced folder is shared only with Muskey on iPhone", status: 403)
        }

        // The downloads that wait for Keep (`WebDownloads`).
        if parts.count >= 2, parts[0] == "api", parts[1] == "downloads" { return await WebDownloads.answer(request, parts: parts) }
        // A route of two parts, with an ID as the third for the routes that take one.
        let route = parts.prefix(2).joined(separator: "/")
        let id = parts.count == 3 ? parts[2] : nil
        let reads = request.method == "GET" || request.method == "HEAD"
        let response = await { () async -> WebResponse in
        switch route {
        case "web/sheet.js", "web/sheet.css", "web/remote.js", "web/remote.css", "web/mic-worklet.js":
            guard reads, parts.count == 2, let url = Bundle.main.url(forResource: parts[1], withExtension: nil, subdirectory: "Web") else { return .notFound }
            return WebLinks.file(url.path, request: request, extra: [("Cache-Control", "no-cache")])
        case "web/noiseblend.svg" where reads && parts.count == 2:
            // Its own type here only: `WebLinks.file` serves the music folders too, where an SVG must never open as a
            // page that runs scripts at the remote's address.
            guard let url = Bundle.main.url(forResource: "noiseblend", withExtension: "svg", subdirectory: "Web"),
                  let data = try? Data(contentsOf: url) else { return .notFound }
            return WebResponse(status: 200, headers: [("Content-Type", "image/svg+xml"), ("Cache-Control", "private, max-age=86400")], body: .data(data))
        case "api/state" where reads && parts.count == 2:
            if request.query["view"] == "song" { await MainActor.run { shared.songShown() } }
            guard var state = await MainActor.run(body: { shared.state() }) else { return .notFound }
            if let file = state.file { state.song = await shared.songID(file: file) }
            state.listeners = WebStream.shared.listeners
            return json(state)
        case "api/links" where reads && parts.count == 2:
            // Open in: a song, an album or an artist of the page on other sites.
            guard let answer = await WebOpenIn.answer(request.query) else { return .text("That is no longer on the Mac", status: 404) }
            return json(answer)
        case "api/nowcover" where reads && parts.count == 2:
            guard let jpeg = await MainActor.run(body: { shared.nowCoverJPEG() }) else { return .notFound }
            return WebResponse(status: 200, headers: [("Content-Type", "image/jpeg"), ("Cache-Control", "no-store")], body: .data(jpeg))
        case "api/appicon" where reads:
            // The icon of a player that runs on the Mac, for the badge on the cover.
            guard let id, let png = await MainActor.run(body: { Self.appIconPNG(id) }) else { return .notFound }
            return WebResponse(status: 200, headers: [("Content-Type", "image/png"), ("Cache-Control", "private, max-age=86400")], body: .data(png))
        case "api/symbol" where reads:
            guard let id, let png = await MainActor.run(body: { shared.symbolPNG(id) }) else { return .notFound }
            return WebResponse(status: 200, headers: [("Content-Type", "image/png"), ("Cache-Control", "private, max-age=86400")], body: .data(png))
        case "api/open" where request.method == "POST" && parts.count == 2:
            // A link of any site that yt-dlp reads plays in Muskey Player, and a Spotify link plays in Spotify. Several
            // links, the songs of a playlist, play one after the other in Muskey Player.
            let isLink = { (link: String) in
                Spotify.uri(from: link) != nil || URL(string: link).map { ["http", "https"].contains($0.scheme?.lowercased() ?? "") && $0.host != nil } == true
            }
            guard let body = try? JSONDecoder().decode(WebOpen.self, from: request.body) else {
                return json(WebJob(CLIResponse(error: "That isn't a link to a song", done: true)))
            }
            if let links = body.links {
                let trimmed = links.prefix(LinkParse.maxEntries).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                guard !trimmed.isEmpty, trimmed.allSatisfy({ isLink($0) && Spotify.uri(from: $0) == nil }) else {
                    return json(WebJob(CLIResponse(error: "Those aren't links to songs", done: true)))
                }
                // The songs of an album that was just added play from the album rather than downloading again.
                let inputs = await MainActor.run { trimmed.map { AlbumAdder.shared.writtenFile(for: $0)?.path ?? $0 } }
                let request = CLIRequest(command: .play, inputs: inputs, headless: WebRemote.headless)
                return json(WebJob(await MainActor.run { CLIService.shared.handle(request) }))
            }
            guard let link = body.link?.trimmingCharacters(in: .whitespacesAndNewlines), isLink(link) else {
                return json(WebJob(CLIResponse(error: "That isn't a link to a song", done: true)))
            }
            // The iPhone app plays a link itself: the Mac downloads it, and the job's file is the song. A Spotify song
            // downloads from the YouTube search that `/api/link` gave for it, with the names that Spotify gives it.
            if body.mode == "file" {
                guard Spotify.uri(from: link) == nil, let url = URL(string: link) else {
                    return json(WebJob(CLIResponse(error: "A Spotify song can only play on the Mac", done: true)))
                }
                let names = LinkNames(title: body.title, artist: body.artist, album: body.album, cover: body.cover)
                let links = body.source == nil && body.albumSource == nil ? nil : SourceLinks.Pair(song: body.source, album: body.albumSource)
                return json(WebJob(await MainActor.run { CLIService.shared.fetch(url, names: names.isEmpty ? nil : names, links: links) }))
            }
            let input = await MainActor.run { AlbumAdder.shared.writtenFile(for: link)?.path ?? link }
            let request = CLIRequest(command: .play, inputs: [input], headless: WebRemote.headless)
            return json(WebJob(await MainActor.run { CLIService.shared.handle(request) }))
        case "api/link" where request.method == "POST" && parts.count == 2:
            // What a link holds, before it plays: a song, or the songs of a playlist or an album.
            guard let body = try? JSONDecoder().decode(WebOpen.self, from: request.body), let link = body.link?.trimmingCharacters(in: .whitespacesAndNewlines),
                  Spotify.uri(from: link) != nil || FilePlayer.url(from: link).map({ !$0.isFileURL }) == true
            else {
                return json(LinkAnswer(error: "That isn't a link"))
            }
            return json(await LinkReader.shared.details(for: link))
        case "api/linkreasons" where request.method == "POST" && parts.count == 2:
            // Why the songs of a list that `/api/link` counted as unavailable can't be played, grouped by the site's
            // reason. The links are the `unavailableLinks` of its answer.
            guard let body = try? JSONDecoder().decode(WebOpen.self, from: request.body), let links = body.links else {
                return json(UnavailableAnswer(error: "Those aren't links to songs"))
            }
            let trimmed = links.prefix(LinkParse.maxEntries).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard trimmed.allSatisfy({ link in
                URL(string: link).map { ["http", "https"].contains($0.scheme?.lowercased() ?? "") && $0.host != nil } == true
            }) else {
                return json(UnavailableAnswer(error: "Those aren't links to songs"))
            }
            return json(await LinkReader.shared.reasons(for: Array(trimmed)))
        case "api/tv" where reads && parts.count == 2:
            // The Apple TVs that Muskey is paired with, and the ones on the network, after a short browse, with the
            // pairing that runs.
            return json(await AppleTVs.shared.listing())
        case "api/tv" where request.method == "POST" && id == "open":
            // Opens Muskey, or the app of `bundle`, on the paired Apple TV named by `tv`, or the only one. The answer is
            // `{"ok": true, "tv": name}` or `{"ok": false, "error": text}`.
            let body = (try? JSONDecoder().decode([String: String].self, from: request.body)) ?? [:]
            do {
                let name = try await AppleTVs.shared.open(bundle: body["bundle"] ?? AppleTVs.muskeyBundle, tv: body["tv"])
                return json(WebTVOpen(ok: true, tv: name, error: nil))
            } catch {
                return json(WebTVOpen(ok: false, tv: nil, error: error.localizedDescription))
            }
        case "api/tv" where request.method == "POST" && id == "pair":
            // Pairing from the iPhone, the iPad or the web remote, for a Mac without a screen. The answer comes once
            // the TV shows its PIN, or with the reason that it didn't.
            let body = (try? JSONDecoder().decode([String: String].self, from: request.body)) ?? [:]
            guard let tv = body["tv"], !tv.isEmpty else { return json(WebTVOpen(ok: false, tv: nil, error: "No Apple TV in the request")) }
            let error = await AppleTVs.shared.startPairing(tv)
            return json(WebTVOpen(ok: error == nil, tv: nil, error: error))
        case "api/tv" where request.method == "POST" && id == "pin":
            // The PIN that the TV shows, which ends the pairing. The PIN itself is never logged.
            let body = (try? JSONDecoder().decode([String: String].self, from: request.body)) ?? [:]
            let (name, error) = await AppleTVs.shared.finishPairing(pin: body["pin"] ?? "")
            return json(WebTVOpen(ok: error == nil, tv: name, error: error))
        case "api/tv" where request.method == "POST" && id == "cancel":
            await AppleTVs.shared.cancelPairing()
            return json(WebTVOpen(ok: true, tv: nil, error: nil))
        case "api/tv" where request.method == "POST" && id == "unpair":
            let body = (try? JSONDecoder().decode([String: String].self, from: request.body)) ?? [:]
            guard let tv = body["tv"], !tv.isEmpty else { return json(WebTVOpen(ok: false, tv: nil, error: "No Apple TV in the request")) }
            await AppleTVs.shared.unpair(tv)
            return json(WebTVOpen(ok: true, tv: nil, error: nil))
        case "api/tv" where request.method == "POST" && id == "music":
            // From Muskey on a TV, with the TV's name: music starts there, or it stopped.
            let body = (try? JSONDecoder().decode([String: String].self, from: request.body)) ?? [:]
            if let tv = body["tv"], !tv.isEmpty { await AppleTVs.shared.music(playing: body["playing"] == "true", on: tv) }
            return json(WebTVOpen(ok: true, tv: nil, error: nil))
        case "api/tv" where request.method == "POST" && id == "volume":
            // The volume of the speaker that the paired Apple TV named by `tv` plays on, from 0 to 1, set to `level` first if
            // that is given. An answer without a level means that only the TV's own remote changes it.
            let body = (try? JSONDecoder().decode([String: String].self, from: request.body)) ?? [:]
            guard let tv = body["tv"], !tv.isEmpty else { return json(WebTVVolume(ok: false, error: "No Apple TV in the request")) }
            let wanted = body["level"].flatMap(Double.init).flatMap { $0.isFinite ? $0 : nil }
            do { return json(WebTVVolume(ok: true, level: try await AppleTVs.shared.volume(of: tv, setting: wanted))) } catch {
                return json(WebTVVolume(ok: false, error: error.localizedDescription))
            }
        case "api/tv" where request.method == "POST" && id == "speaker":
            // The speaker that music plays on, for the paired Apple TV named by `tv`: its `speaker` and `name`, or neither to
            // leave the TV as it is. With `now`, the TV switches before the next song that is handed to it.
            let body = (try? JSONDecoder().decode([String: String].self, from: request.body)) ?? [:]
            guard let tv = body["tv"], !tv.isEmpty else { return json(WebTVOpen(ok: false, tv: nil, error: "No Apple TV in the request")) }
            let speaker = body["speaker"].flatMap { id in id.isEmpty ? nil : TVSpeaker(id: id, name: body["name"] ?? id) }
            let error = await AppleTVs.shared.choose(speaker, for: tv, now: body["now"] == "true")
            return json(WebTVOpen(ok: error == nil, tv: nil, error: error))
        case "api/linkcover" where reads && parts.count == 2:
            // A cover that `/api/link` named, since the page may only load pictures from the Mac.
            guard let url = request.query["url"], let cover = await LinkReader.shared.cover(url) else { return .notFound }
            return WebResponse(status: 200, headers: [("Content-Type", cover.type), ("Cache-Control", "private, max-age=3600")], body: .data(cover.data))
        case "api/album" where request.method == "POST" && parts.count == 2:
            // Add Album: the Mac downloads every song of an album into the synced folder, and the iPhone's folder sync
            // brings them over. The answer is the job, which `/api/album/ID` tells about until it is done.
            guard let body = try? JSONDecoder().decode(WebOpen.self, from: request.body), let link = body.link?.trimmingCharacters(in: .whitespacesAndNewlines),
                  AlbumNames.kind(of: link) != nil
            else { return .text("That isn't a link to an album", status: 400) }
            return json(await MainActor.run { AlbumAdder.shared.add(link, quiet: WebRemote.headless == true).status.marked() })
        case "api/album" where reads && parts.count == 3:
            guard let id, let status = await MainActor.run(body: { AlbumAdder.shared.job(id)?.status.marked() }) else { return .notFound }
            return json(status)
        case "api/album" where request.method == "POST" && parts.count == 3:
            // Keep or Delete, from the ✕ of the album on the iPhone or the web remote: the Mac stops the add, and keeps
            // the songs that finished or deletes every song of it. The answer is the status, which says how it ended
            // once the add stopped.
            guard let id, let body = try? JSONDecoder().decode([String: String].self, from: request.body), let end = body["end"], ["keep", "delete"].contains(end)
            else { return .text("Send {\"end\": \"keep\"} or {\"end\": \"delete\"}", status: 400) }
            let status = await MainActor.run { () -> AlbumStatus? in
                guard AlbumAdder.shared.job(id) != nil else { return nil }
                if end == "keep" { ActiveDownloads.shared.keep(id) } else { ActiveDownloads.shared.delete(id) }
                return AlbumAdder.shared.job(id)?.status.marked()
            }
            guard let status else { return .notFound }
            log.info("remote: an album was stopped with \(end == "keep" ? "Keep" : "Delete", privacy: .public)")
            return json(status)
        case "api/playlists" where reads && parts.count == 2:
            // The albums made from playlists that get the songs added to the playlist later.
            return json(await MainActor.run { PlaylistSyncer.shared.answer })
        case "api/playlists" where request.method == "POST" && parts.count == 2:
            // Sync on or off for an album, Sync Now, and the videos that the iPhone added when no Mac answered.
            guard var body = try? JSONDecoder().decode(PlaylistSyncRequest.self, from: request.body) else { return .text("Unreadable request", status: 400) }
            // The web remote names only the link, also of an album that an earlier run of Muskey added.
            if body.on == true, body.folder == nil, await MainActor.run(body: { AlbumAdder.shared.added(body.link) == nil }),
               let found = await PlaylistSyncer.shared.findAlbum(body.link)
            {
                (body.album, body.artist, body.folder) = (found.album, found.artist, found.folder)
            }
            let failure = await MainActor.run { [body] in PlaylistSyncer.shared.handle(body, shown: WebRemote.headless != true) }
            if let failure { return .text(failure, status: 400) }
            return json(await MainActor.run { PlaylistSyncer.shared.answer })
        case "api/upload" where request.method == "POST" && parts.count == 2:
            guard let file = request.bodyFile else { return .text("Send the song as the body", status: 400) }
            let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
            log.info("\(String(format: "remote: received %@ from a phone (%.1f MB)", file.lastPathComponent, Double(size) / 1_000_000), privacy: .public)")
            let play = CLIRequest(command: .play, inputs: [file.path], headless: WebRemote.headless)
            return json(WebJob(await MainActor.run { CLIService.shared.handle(play) }))
        case "api/jump" where reads && parts.count == 2:
            // Jump to: the songs, albums and artists of the music folders that the query names, best first.
            return json(await WebJump.answer(request.query["q"] ?? ""))
        case "api/jump" where request.method == "POST" && parts.count == 2:
            guard let pick = try? JSONDecoder().decode(WebJump.Pick.self, from: request.body) else { return .text("Unreadable request", status: 400) }
            guard let paths = await WebJump.paths(pick) else { return json(WebJob(CLIResponse(error: "That is no longer on the Mac", done: true))) }
            let play = CLIRequest(command: .play, inputs: paths, headless: WebRemote.headless)
            return json(WebJob(await MainActor.run { CLIService.shared.handle(play) }))
        case "api/files" where reads && parts.count == 2:
            return json(await shared.macFiles(matching: request.query["q"] ?? ""))
        case "api/folder" where reads && parts.count == 2:
            guard let folder = await shared.macFolder(id: request.query["id"], sort: request.query["sort"] ?? "name") else { return .notFound }
            return json(folder)
        case "api/spotify" where request.method == "POST" && parts.count == 2:
            guard let body = try? JSONDecoder().decode([String: String].self, from: request.body), let link = body["link"], Spotify.uri(from: link) != nil else {
                return json(WebJob(CLIResponse(error: "That isn't a Spotify link", done: true)))
            }
            // The Mac's sound follows the output picked on the phone, so the request itself doesn't mute it.
            let request = CLIRequest(command: .play, inputs: [link], headless: WebRemote.headless)
            return json(WebJob(await MainActor.run { CLIService.shared.handle(request) }))
        case "api/live" where request.method == "POST" && parts.count == 2:
            guard let action = try? JSONDecoder().decode(WebLive.self, from: request.body) else { return .text("Unreadable request", status: 400) }
            if let key = action.key, Int(key) == nil, key.range(of: #"^[A-G](#|b)?m?$"#, options: .regularExpression) == nil { return .text("Wrong key", status: 400) }
            if let speed = action.speed, !(0.5 ... 1.5).contains(speed) { return .text("Wrong speed", status: 400) }
            if let stems = action.stems, !stems.allSatisfy(stemNames.contains) { return .text("Wrong instruments", status: 400) }
            if action.stems != nil { await MainActor.run { shared.phoneStems() } }
            var play = CLIRequest(command: .play, headless: WebRemote.headless)
            play.key = action.key
            play.speed = action.speed
            play.stems = action.stems
            play.keepKey = action.keepKey
            play.keepTempo = action.keepTempo
            play.keepInstruments = action.keepInstruments
            let request = play
            return json(WebJob(await MainActor.run { CLIService.shared.handle(request) }))
        case "api/stream" where request.method == "GET" && parts.count == 2:
            // The Mac's output with no end, at the rate in the header: AAC in ADTS frames with `format=aac`, or 16-bit
            // stereo PCM, also for a page that asked for AAC at a rate that AAC can't be encoded at. The page reads the
            // format from the Content-Type.
            // A link on another site can't open the stream in the phone's browser, which would mute the Mac.
            if request.headers["sec-fetch-site"] == "cross-site" { return .text("Wrong origin", status: 403) }
            let rate = WebStream.shared.rate
            let aac = request.query["format"] == "aac" && ADTSEncoder.supports(rate)
            // An audio element can only play the compressed stream, which has no form at this rate.
            if !aac, request.query["element"] != nil { return .text("No compressed stream at this rate", status: 415) }
            // An audio element asks for the first two bytes before it asks for the stream, and keeps that connection
            // open when the answer has no end, so the phone would get the audio twice. The probe gets the two bytes
            // that every ADTS frame starts with.
            if aac, request.headers["range"] == "bytes=0-1" {
                return WebResponse(status: 206, headers: [
                    ("Content-Type", "audio/aac"), ("Content-Range", "bytes 0-1/*"), ("Cache-Control", "no-store"),
                ], body: .data(Data([0xFF, 0xF1])))
            }
            let client = request.query["client"].map { String($0.prefix(64)) }
            return WebResponse(status: 200, headers: [
                ("Content-Type", aac ? "audio/aac" : "application/octet-stream"), ("Cache-Control", "no-store"), ("X-Sample-Rate", String(Int(rate))),
            ], body: .stream { sink in _ = WebStream.shared.add(sink, aac: aac, client: client) })
        case "api/mic" where request.method == "POST" && id == "samples":
            // A phone's microphone, a quarter second at a time, 16-bit at the rate that the phone started with. `at` is
            // the frame of the recording that the samples start at, so a lost request leaves a gap and not a shift.
            guard let at = request.query["at"].flatMap(Int64.init), request.body.count % 2 == 0,
                  let token = request.query["id"], let current = phoneToken.withLock({ $0 }), same(token, current),
                  let recorder = phoneRecorder.withLock({ $0 })
            else { return .text("Nothing records from this phone", status: 410) }
            return recorder.feed(request.body, at: at) ? WebResponse(status: 204) : .text("The recording stopped", status: 410)
        case "api/mic" where request.method == "POST" && parts.count == 2:
            guard var action = try? JSONDecoder().decode(WebMic.self, from: request.body), action.valid else {
                return .text("Unreadable request", status: 400)
            }
            if action.action == "start", action.source == "phone" { action.token = randomHex() }
            let sent = action
            if let refused = await MainActor.run(body: { shared.mic(sent) }) { return .text(refused, status: 409) }
            if let token = sent.token { return json(["id": token]) }
            return WebResponse(status: 204)
        case "api/log" where request.method == "POST" && parts.count == 2:
            guard let body = try? JSONDecoder().decode([String: String].self, from: request.body), let message = body["message"] else {
                return .text("Unreadable request", status: 400)
            }
            await MainActor.run { shared.pageLog(message, level: body["level"]) }
            return WebResponse(status: 204)
        case "api/transport" where request.method == "POST" && parts.count == 2:
            guard let action = try? JSONDecoder().decode(WebTransport.self, from: request.body), action.valid else {
                return .text("Unreadable request", status: 400)
            }
            if let refused = await MainActor.run(body: { shared.transport(action) }) { return .text(refused, status: 409) }
            return WebResponse(status: 204)
        case "api/loop" where request.method == "POST" && parts.count == 2:
            guard let action = try? JSONDecoder().decode(WebLoop.self, from: request.body), action.valid else {
                return .text("Unreadable request", status: 400)
            }
            if let refused = await MainActor.run(body: { shared.loop(action) }) { return .text(refused, status: 409) }
            return WebResponse(status: 204)
        case "api/shuffle" where request.method == "POST" && parts.count == 2:
            // The songs that Muskey Player plays, in a new smart shuffle after the song that plays. A 409 says why
            // nothing was shuffled: Muskey Player plays nothing, or a single song.
            if let refused = await MainActor.run(body: { shared.shuffle() }) { return .text(refused, status: 409) }
            return WebResponse(status: 204)
        case "api/volume" where request.method == "POST" && parts.count == 2:
            guard let body = try? JSONDecoder().decode(WebVolume.self, from: request.body), let stem = Stem.allCases.first(where: { $0.name.lowercased() == body.stem }),
                  body.volume.isFinite, (0 ... 1.5).contains(body.volume)
            else { return .text("Unreadable request", status: 400) }
            await MainActor.run {
                shared.phoneStems()
                shared.volume(stem, body.volume)
            }
            return WebResponse(status: 204)
        case "api/bpm" where request.method == "POST" && parts.count == 2:
            guard let body = try? JSONDecoder().decode([String: String].self, from: request.body), let way = body["scale"], way == "up" || way == "down" else {
                return .text("Unreadable request", status: 400)
            }
            guard let bpm = await MainActor.run(body: { shared.scaleBPM(way == "up") }) else { return .text("The song has no tempo", status: 409) }
            return json(["bpm": bpm])
        case "api/waveform" where reads && parts.count == 2:
            // The levels as the HUD keeps them, 50 a second and one byte each, 0 for a moment that wasn't heard yet.
            // While some instruments are off, the row of each instrument comes with them, on the same scale, and the
            // phone shows the ones that play.
            var found: (SongWaveform, [Stem])?
            if let song = request.query["song"] {
                // A song of the folders that plays somewhere else, such as on an Apple TV: the whole waveform of its
                // file, which the phone draws while the TV plays it.
                guard let wave = await shared.libraryWaveform(song) else { return .notFound }
                found = (wave, [])
            } else {
                found = await MainActor.run(body: { shared.waveform().map { ($0, shared.waveLanes($0)) } })
            }
            // With the HUD's waveform turned off, a file of Muskey Player still gives the phone its whole waveform.
            if found == nil, let wave = await shared.readFileWaveform() { found = (wave, []) }
            guard let (wave, lanes) = found else { return .notFound }
            let rows = lanes.compactMap { stem -> WebWave.Lane? in
                guard let data = wave.stems?[stem.rawValue] else { return nil }
                return WebWave.Lane(name: stem.name.lowercased(), levels: data.base64EncodedString())
            }
            return json(WebWave(duration: wave.duration, rate: SongWaveform.rate, levels: wave.levels.base64EncodedString(), lanes: rows.isEmpty ? nil : rows))
        case "api/leave" where request.method == "POST" && parts.count == 2:
            // The phone picked the Mac in its output menu. The iPhone app names its stream, which ends at once.
            let client = (try? JSONDecoder().decode([String: String].self, from: request.body))?["client"]
            WebStream.shared.leave(client: client)
            return WebResponse(status: 204)
        case "api/mute" where request.method == "POST" && parts.count == 2:
            guard let body = try? JSONDecoder().decode([String: Bool].self, from: request.body), let muted = body["muted"] else {
                return .text("Unreadable request", status: 400)
            }
            await MainActor.run { shared.mute(muted) }
            return WebResponse(status: 204)
        case "api/settings" where reads && parts.count == 2:
            // The Mac's settings that the iPhone app and the web remote show in their own Settings.
            return json(await MainActor.run { WebSettings.current() })
        case "api/settings" where request.method == "POST" && parts.count == 2:
            // `{onlineKeys}` from the switch in the iPhone app's or the web remote's Settings. Preferences publishes the
            // change, so the Mac's Settings window shows it at once, and the next listing for the iPhone carries it.
            guard let change = WebSettings.change(request.body) else { return .text("Unreadable request", status: 400) }
            let now = await MainActor.run { () -> WebSettings in
                let prefs = Preferences.shared
                if let on = change.onlineKeys, prefs.onlineKeys != on { prefs.onlineKeys = on }
                return WebSettings.current()
            }
            log.info("remote: Noiseblend integration is \(now.onlineKeys == true ? "on" : "off", privacy: .public) from \(app ? "the iPhone app" : "the web remote", privacy: .public)")
            return json(now)
        case "api/tags" where reads && parts.count == 2:
            // The tags of songs of Recent songs or Files, by their ids, for the fields of the tag editor.
            let ids = (request.query["songs"] ?? "").split(separator: ",").map(String.init)
            guard ids.count <= Self.tagLimit else { return .text("Too many songs", status: 400) }
            return json(await shared.tags(ids))
        case "api/tags" where reads && id == "covers":
            // The different covers of songs, for the picker of an album's cover: a song that carries each one, whose
            // `/api/cover` gives the picture, with every song that carries the same picture.
            let ids = (request.query["songs"] ?? "").split(separator: ",").map(String.init)
            guard ids.count <= Self.tagLimit else { return .text("Too many songs", status: 400) }
            return json(await shared.differentCovers(ids))
        case "api/tags" where request.method == "POST" && parts.count == 2:
            // `{songs, set, album}`: the fields of `set` written into every song, as one change for the whole album with
            // `album`. A cover comes as base64 JPEG data, and an empty one removes the cover. A batch,
            // `{edits: [{songs, set}], order}`, writes a change for each set of songs and numbers the songs of `order`
            // 1…n, all as one step of Undo.
            guard let body = try? JSONDecoder().decode(WebTagEdit.self, from: request.body), !body.ids.isEmpty, body.ids.count <= Self.tagLimit else {
                return .text("Unreadable request", status: 400)
            }
            return json(await shared.editTags(body))
        case "api/tags" where request.method == "POST" && id == "order":
            // `{songs}` in their new order: numbered 1…n, with n as the count.
            guard let body = try? JSONDecoder().decode(WebTagEdit.self, from: request.body), let songs = body.songs, !songs.isEmpty,
                  songs.count <= Self.tagLimit
            else {
                return .text("Unreadable request", status: 400)
            }
            return json(await shared.orderTags(songs))
        case "api/tags" where request.method == "POST" && id == "undo":
            return json(await shared.undoTags())
        case "api/tags" where reads && id == "clean":
            // Whether the wands of the tag editor show. Without a language model in Settings, they clean up with rules.
            return json(WebCleaned(available: TagSuggest.canClean))
        case "api/tags" where request.method == "POST" && id == "clean":
            // `{title, artist, song}`: the title and the artist that the language model reads from the typed ones, or
            // from the song's file name when the title is empty. `{songs: [{title, artist, song}]}` asks about several
            // songs at once and answers with `songs`, an answer or null for each.
            guard let body = try? JSONDecoder().decode(WebClean.self, from: request.body) else { return .text("Unreadable request", status: 400) }
            return json(await shared.cleanTags(body))
        case "api/tags" where reads && id == "suggest":
            guard let song = request.query["song"] else { return .text("No song", status: 400) }
            return json(await shared.suggestTags(song))
        case "api/playlist-songs" where request.method == "POST" && parts.count == 2:
            // `{songs, from, to}`: Take Out of Playlist without `to`, and Add to Playlist with the playlist album in `to`.
            // `from` is the playlist that the songs show in on the iPhone. Both take an album's id or its playlist link.
            guard let body = try? JSONDecoder().decode(WebPlaylistSongs.self, from: request.body), !body.songs.isEmpty,
                  body.songs.count <= Self.tagLimit
            else {
                return .text("Unreadable request", status: 400)
            }
            return json(await shared.movePlaylistSongs(body))
        case "api/songs" where reads && parts.count == 2:
            return json(await shared.songs().map(\.song))
        case "api/artists" where reads && parts.count == 2:
            // The artists of the music folders, most songs first, which the Artist fields of the tag editor complete from.
            return json(await shared.artists())
        case "api/cover" where reads:
            // With `album=1`, the picture that the song's album or shelf shows in place of the song's cover, when it has one.
            if let id, request.query["album"] == "1", let path = await shared.file(of: id), let picture = await TagEdit.albumPicture(of: URL(fileURLWithPath: path)) {
                return WebResponse(status: 200, headers: [("Content-Type", "image/jpeg"), ("Cache-Control", "private, no-cache")], body: .data(picture))
            }
            guard let id, let jpeg = await shared.cover(id) else { return .notFound }
            return WebResponse(status: 200, headers: [("Content-Type", "image/jpeg"), ("Cache-Control", "private, max-age=600")], body: .data(jpeg))
        case "api/song" where reads:
            guard let id, let path = await shared.file(of: id) else { return .notFound }
            return WebLinks.file(path, request: request)
        case "api/play", "api/write":
            guard request.method == "POST", parts.count == 2 else { return .notFound }
            guard let action = try? JSONDecoder().decode(WebAction.self, from: request.body) else { return .text("Unreadable request", status: 400) }
            return await shared.run(action, write: parts[1] == "write")
        case "api/separate" where request.method == "POST" && parts.count == 2:
            // The iPhone app has the Mac separate a song of its folders, or a song that the iPhone sent before, and then
            // downloads the stems as the job's file.
            guard let body = try? JSONDecoder().decode([String: String].self, from: request.body) else { return .text("Unreadable request", status: 400) }
            let path: String?
            if let song = body["song"] {
                path = await shared.libraryFile(song)
            } else if let hash = Self.separationHash(body["hash"]) {
                path = Self.separationUpload(hash)?.path
            } else {
                return .text("No song", status: 400)
            }
            guard let path else { return .text("Send the song", status: 404) }
            return json(WebJob(await MainActor.run { CLIService.shared.separate(path) }))
        case "api/separate" where request.method == "PUT" && id == "upload":
            guard let file = request.bodyFile, let hash = Self.separationHash(request.headers["x-content-hash"]) else {
                return .text("Send the song as the body", status: 400)
            }
            let name = Self.songName(request.headers["x-file-name"])
            let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
            log.info("\(String(format: "remote: received a song to separate from a phone (%.1f MB)", Double(size) / 1_000_000), privacy: .public)")
            do {
                let kept = try await Task.detached(priority: .userInitiated) { try Self.keepSeparationUpload(file, hash: hash, name: name) }.value
                // A file of windows for `api/instruments` is separated window by window by that job, never whole.
                // So is a song for the accurate separation, which `api/accurate` starts.
                if ["instruments", "accurate"].contains(request.headers["x-muskey-keep"] ?? "") { return json(["kept": true]) }
                return json(WebJob(await MainActor.run { CLIService.shared.separate(kept.path) }))
            } catch {
                try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
                return .text(error.localizedDescription, status: 409)
            }
        case "api/lyrics" where reads && parts.count == 2:
            // The iPhone app can ask its Mac for a song's lyrics by its names and length, and the Mac looks them up as it
            // does for the HUD.
            guard let title = request.query["title"], !title.isEmpty else { return .text("No title", status: 400) }
            let answer = await Self.lyricsFinder.lookup(title: title, artist: request.query["artist"] ?? "", album: request.query["album"],
                                                        duration: request.query["duration"].flatMap(Double.init))
            return json(WebLyrics(answer))
        case "api/lyrics" where request.method == "POST" && parts.count == 3 && parts[2] == "timing":
            // `{song, timing}`: how far a device moved the lines of a song's lyrics (`LyricsTiming.text`), which the Mac keeps
            // in the tags of the song's file for every device, unless the file has a newer one.
            guard let body = try? JSONDecoder().decode([String: String].self, from: request.body), let song = body["song"],
                  let timing = LyricsTiming(text: body["timing"])
            else { return .text("Unreadable request", status: 400) }
            guard let path = await shared.file(of: song) else { return .text("No such song", status: 404) }
            guard await TagEdit.keep(timing, in: URL(fileURLWithPath: path)) else { return .text("The timing can't be kept in this file", status: 409) }
            return json(["kept": true])
        case "api/notes", "api/lyrics", "api/instruments":
            // The iPhone app has the Mac transcribe an instrument of a song, find the lines of its lyrics in the vocals,
            // or write the lyrics that Whisper hears in the vocals (`"write": true`, for a song that no lyrics source
            // has), for a song of the folders or one that the iPhone sent before. The result is the job's file. For
            // instruments, the iPhone sent a file of windows of a recording, each `window` seconds long, and the result
            // is the level of each instrument in each window.
            guard request.method == "POST", parts.count == 2 else { return .notFound }
            guard let body = try? JSONDecoder().decode(WebWork.self, from: request.body) else { return .text("Unreadable request", status: 400) }
            let work: PhoneWork
            if parts[1] == "instruments" {
                guard let window = body.window, window.isFinite, window >= 1, window <= 60 else { return .text("No window", status: 400) }
                work = .instruments(window: window)
            } else if parts[1] == "notes" {
                guard let stem = Stem.allCases.first(where: { $0.name.lowercased() == body.stem }) else { return .text("No instrument", status: 400) }
                if let from = body.from, let to = body.to, !(from.isFinite && to.isFinite && from >= 0 && to > from) { return .text("No part", status: 400) }
                work = .notes(stem, body.from.flatMap { from in body.to.map { from ... $0 } })
            } else if body.write == true {
                work = .write
            } else {
                guard let lines = body.lines, !lines.isEmpty, lines.count < 2000 else { return .text("No lyrics", status: 400) }
                work = .lyrics(lines)
            }
            let path: String?
            if let song = body.song {
                path = await shared.libraryFile(song)
            } else if let hash = Self.separationHash(body.hash) {
                path = Self.separationUpload(hash)?.path
            } else {
                return .text("No song", status: 400)
            }
            guard let path else { return .text("Send the song", status: 404) }
            return json(WebJob(await MainActor.run { CLIService.shared.work(work, path: path) }))
        case "api/key" where request.method == "POST" && parts.count == 2:
            // Analyze on the iPhone and the web remote: the key and tempo of a song of the folders or of Recents, by its id
            // in the listing.
            guard let body = try? JSONDecoder().decode([String: String].self, from: request.body), let song = body["song"] else {
                return .text("No song", status: 400)
            }
            guard let path = await shared.file(of: song) else { return .text("No such song", status: 404) }
            let known: @Sendable ([[String?]]) async -> [KnownSong?] = { songs in await MainActor.run { shared.known(songs) } }
            // How the song sounds is measured with it, in one write of its tags, once the model is here.
            if SongListener.installed { _ = await WebLibrary.shared.measure(URL(fileURLWithPath: path), known: known) }
            let found = await WebLibrary.shared.key(of: path, known: known)
            return json(WebKey(key: found.key, bpm: found.bpm, sound: await WebLibrary.shared.sound(of: path)))
        case "api/sounds" where reads && parts.count == 2:
            // How the songs of the folders sound, for the presets of a device that doesn't have the files itself.
            return json(await WebLibrary.shared.sounds(await shared.folderIndex(), since: request.query["version"]))
        case "api/presets" where reads && parts.count == 2:
            return json(await MainActor.run { LibraryPresets.shared.list })
        case "api/presets" where request.method == "POST" && parts.count == 2:
            // A device's presets: the Mac keeps the newer change of each one, and answers with the list after them.
            guard let body = try? JSONDecoder().decode(SongPresetList.self, from: request.body) else { return .text("Unreadable request", status: 400) }
            return json(await MainActor.run { LibraryPresets.shared.merge(body) })
        case "api/presets" where request.method == "POST" && id == "play":
            // The web remote plays a preset on the Mac.
            guard let body = try? JSONDecoder().decode([String: String].self, from: request.body), let preset = body["id"] else {
                return .text("No blend", status: 400)
            }
            let refusal = await MainActor.run { () -> String? in shared.playPreset.map { $0(preset) } ?? "Muskey is closing" }
            if let refusal { return .text(refusal, status: 409) }
            return json(["ok": true])
        case "api/presets" where request.method == "POST" && id == "judge":
            guard let body = try? JSONDecoder().decode([String: String].self, from: request.body),
                  let kind = body["verdict"].flatMap(SongPreset.Verdict.Kind.init(rawValue:)) else { return .text("No verdict", status: 400) }
            if let refusal = await MainActor.run(body: { shared.judge(kind) }) { return .text(refusal, status: 409) }
            return WebResponse(status: 204)
        case "api/presets" where reads && id == "ties":
            // How related the library's artists are, for the queues that the Apple TV makes.
            return json(ArtistTiesStore.shared.ties)
        case "api/presets" where reads && id == "names":
            // How well songs fit the blends by their names, for the queues of the other devices.
            return json(NameMatches.Listing(asks: await MainActor.run { NameMatcher.ready }, matches: NameMatchStore.shared.matches))
        case "api/presets" where reads && id == "shown":
            return json(await MainActor.run { LibraryPresets.shared.shown.map { WebPreset($0) } })
        case "api/presets" where reads && id == "cover":
            guard let wanted = request.query["id"], let preset = await MainActor.run(body: { LibraryPresets.shared.list[wanted] }),
                  let image = PresetCover.draw(PresetCover.Look(preset), name: request.query["plain"] == nil ? preset.name : nil, pixels: 600),
                  let data = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.88]) else { return .notFound }
            return WebResponse(status: 200, headers: [("Content-Type", "image/jpeg"), ("Cache-Control", "private, max-age=600")], body: .data(data))
        case "api/presets" where reads && id == "art":
            // The painted picture of a cover by its id, or without one, which pictures this Mac has and whether it can paint.
            guard let wanted = request.query["id"] else { return json(PresetArt.Listing(ids: PresetArt.all, paints: PresetPainter.ready)) }
            guard let picture = PresetArt.data(wanted) else { return .notFound }
            return WebResponse(status: 200, headers: [("Content-Type", "image/jpeg"), ("Cache-Control", "private, max-age=31536000, immutable")], body: .data(picture))
        case "api/presets" where request.method == "POST" && id == "art":
            // A picture that another device painted, as Base64 under its id.
            guard let body = try? JSONDecoder().decode([String: String].self, from: request.body), let sent = body["id"],
                  let picture = body["picture"].flatMap({ Data(base64Encoded: $0) }), PresetArt.keep(picture, expected: sent) != nil else {
                return .text("Unreadable picture", status: 400)
            }
            return json(["ok": true])
        case "api/presets" where request.method == "POST" && id == "paint":
            // New cover on a device that has no key itself. The answer names the picture, which the device fetches and saves with
            // its preset.
            guard let preset = try? JSONDecoder().decode(SongPreset.self, from: request.body) else { return .text("Unreadable request", status: 400) }
            do {
                let (library, others) = await MainActor.run { (LibraryPresets.shared.library, LibraryPresets.shared.list.arts(besides: preset.id)) }
                return json(try await PresetPainter.paint(preset, in: library, besides: others))
            } catch {
                return .text((error as? any PresetPaintingFailure)?.shown ?? "No picture", status: 409)
            }
        case "api/analyze" where reads && parts.count == 2:
            return json(await MainActor.run { WebAnalyze.now })
        case "api/analyze" where request.method == "POST" && parts.count == 2:
            // Analyze library on the iPhone, for the songs of this Mac: the Mac downloads the model first when the iPhone asked
            // about it.
            guard let body = try? JSONDecoder().decode([String: String].self, from: request.body), let action = body["action"] else {
                return .text("No action", status: 400)
            }
            await MainActor.run { action == "stop" ? LibraryAnalyzer.shared.stop() : LibraryAnalyzer.shared.analyzeWithModel() }
            return json(await MainActor.run { WebAnalyze.now })
        case "api/work" where reads && parts.count == 2:
            // The long operations of the Mac, for the card on the home view (`WebOperations`).
            return json(await MainActor.run { WebOperations.answer() })
        case "api/work" where request.method == "POST" && parts.count == 2:
            guard let body = try? JSONDecoder().decode([String: String].self, from: request.body), let work = body["id"], let action = body["action"] else {
                return .text("Send {\"id\": …, \"action\": …}", status: 400)
            }
            guard await MainActor.run(body: { WebOperations.act(work, action) }) else { return .text("That is no longer on the Mac", status: 404) }
            return json(await MainActor.run { WebOperations.answer() })
        case "api/accurate" where reads && parts.count == 2:
            // The accurate separation for the iPhone app: whether the Mac can run it, how long it takes, and the job.
            let status = await MainActor.run { Self.accurateStatus() }
            return json(await Self.namingSong(status))
        case "api/accurate" where request.method == "POST" && parts.count == 2:
            // Starts the accurate separation of a song of the folders, or of a song that the iPhone sent with
            // `x-muskey-keep: accurate`, or for the web remote, of the song that Muskey Player plays (`playing`, its ID
            // in the state). It runs in a process of its own on the Mac, one song at a time.
            // A Mac without the model downloads it first, and separates the song once it is installed.
            guard await MainActor.run(body: { AccurateModel.supported }) else {
                return .text("The Mac doesn't have the memory for the accurate separation", status: 503)
            }
            guard let body = try? JSONDecoder().decode([String: String].self, from: request.body) else { return .text("Unreadable request", status: 400) }
            let song = body["song"], hash = Self.separationHash(body["hash"])
            let path: String?
            if let playing = body["playing"] {
                // The song that the page showed when Run was tapped, which may have moved on since.
                guard let file = await MainActor.run(body: { shared.playingFile() }), await shared.songID(file: file) == playing else {
                    return .text("The song no longer plays on the Mac", status: 404)
                }
                path = file
            } else if let song {
                path = await shared.libraryFile(song)
            } else if let hash {
                path = Self.separationUpload(hash)?.path
            } else {
                return .text("No song", status: 400)
            }
            guard let path else { return .text("Send the song", status: 404) }
            let name = body["name"].flatMap { $0.isEmpty ? nil : $0 } ?? ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            let (status, busy) = await MainActor.run {
                AccurateModel.installed ? Self.startAccurate(path, name: name, song: song, hash: hash)
                    : Self.waitForAccurateModel(path, name: name, song: song, hash: hash)
            }
            let response = json(await Self.namingSong(status))
            return busy ? WebResponse(status: 409, headers: response.headers, body: response.body) : response
        case "api/accurate" where request.method == "POST" && id == "cancel":
            await MainActor.run {
                Self.stopAccurateModelWait()
                AccurateSeparation.shared.cancel()
            }
            return WebResponse(status: 204)
        case "api/accurate" where request.method == "POST" && id == "resume":
            // Resume: a paused separation goes on from the last window that its process finished.
            await MainActor.run { AccurateSeparation.shared.resume() }
            return WebResponse(status: 204)
        case "api/accurate" where reads && id == "file":
            // The stems of the accurate separation, as a stems file of version 2, or packed like `api/stems`.
            var path: String?
            if let song = request.query["song"] {
                path = await shared.libraryFile(song)
            } else if let hash = Self.separationHash(request.query["hash"]) {
                path = Self.separationUpload(hash)?.path
            }
            guard let path, let stems = StemsCache.accurateURL(for: path), FileManager.default.fileExists(atPath: stems.path) else { return .notFound }
            return WebLinks.file(await stemsToSend(stems.path, request: request), request: request)
        case "api/job" where reads:
            guard let id else { return .notFound }
            return json(WebJob(await MainActor.run { CLIService.shared.handle(CLIRequest(command: .job, job: id)) }))
        case "api/cancel" where request.method == "POST":
            guard let id else { return .notFound }
            _ = await MainActor.run { CLIService.shared.handle(CLIRequest(command: .cancel, job: id)) }
            return WebResponse(status: 204)
        case "api/file" where reads && parts.count == 2:
            // A song of the folders for the iPhone app, with the hash of its content.
            guard let song = request.query["song"], let path = await shared.libraryFile(song) else { return .notFound }
            let hash = await Task.detached(priority: .userInitiated) { ContentHash.of(URL(fileURLWithPath: path)) }.value
            return WebLinks.file(path, request: request, extra: hash.map { [("X-Content-Hash", $0)] } ?? [])
        case "api/file" where reads:
            guard let id, let path = await MainActor.run(body: { CLIService.shared.output(of: id) }) else { return .notFound }
            return WebLinks.file(await stemsToSend(path, request: request), request: request)
        case "api/hello" where reads && parts.count == 2:
            return json(hello())
        case "api/library" where reads && parts.count == 2:
            let index = await shared.folderIndex()
            let listing = await WebLibrary.shared.listing(index) { songs in await MainActor.run { shared.known(songs) } }
            return json(listing)
        case "api/library" where request.method == "POST" && id == "trash":
            // Delete on the iPhone: songs of the folders by their paths in the listing, and files of the Synced folder by
            // their paths in it, go to the Trash. Only the iPhone app, which holds the key itself, deletes anything.
            guard app else { return .text("Only the iPhone app deletes songs", status: 403) }
            guard let body = try? JSONDecoder().decode([String: [String]].self, from: request.body) else { return .text("Unreadable request", status: 400) }
            let paths = body["paths"] ?? [], synced = body["synced"] ?? []
            guard paths.count + synced.count <= WebTrash.limit else { return .text("Too many songs", status: 400) }
            let roots = WebLibrary.roots(of: await shared.folderIndex())
            let result = await Task.detached(priority: .userInitiated) { Self.trash(paths, synced: synced, roots: roots) }.value
            await shared.forgetFolderIndex()
            log.info("remote: moved \(result.moved.count + result.synced.count) songs to the Trash, \(result.refused.count) refused")
            return json(result)
        case "api/library" where request.method == "POST" && id == "unshare":
            // Remove on a folder of the iPhone's list: the folder leaves Settings > Library, and nothing on disk changes.
            guard app else { return .text("Only the iPhone app changes the folders", status: 403) }
            guard let body = try? JSONDecoder().decode([String: String].self, from: request.body), let name = body["folder"] else {
                return .text("No folder", status: 400)
            }
            guard let folders = await shared.unshare(name) else { return .text("No folder of that name", status: 404) }
            return json(["folders": folders])
        case "api/shelves" where reads && parts.count == 2:
            // The two shelves and the hidden albums of the library, which the iPhones, iPads and Apple TVs share.
            return json(await MainActor.run { AlbumMarks.marks })
        case "api/shelves" where request.method == "POST" && parts.count == 2:
            // A device's shelves and hidden albums: the Mac keeps the newer change of each album, and answers with the
            // lists after them.
            guard let body = try? JSONDecoder().decode(ShelfMarks.self, from: request.body) else { return .text("Unreadable request", status: 400) }
            return json(await MainActor.run { AlbumMarks.merge(body) })
        case "api/recordings" where reads && parts.count == 2:
            // The recordings of the library's Recordings tab, newest first, which the Apple TV plays from its Recordings box.
            let files = await Task.detached(priority: .userInitiated) { RecordingShelf.list() }.value
            return json(files.map(WebRecording.init))
        case "api/recordings" where reads && id == "file":
            guard let wanted = request.query["id"] else { return .notFound }
            let files = await Task.detached(priority: .userInitiated) { RecordingShelf.list(durations: false) }.value
            guard let file = files.first(where: { WebRecording.id(of: $0) == wanted }) else { return .notFound }
            return WebLinks.file(file.url.path, request: request)
        case "api/albumcover" where reads && parts.count == 2:
            guard let artist = request.query["artist"], let album = request.query["album"] else { return .notFound }
            let index = await shared.folderIndex()
            guard let jpeg = await WebLibrary.shared.cover(artist: artist, album: album, index: index) else { return .notFound }
            return WebResponse(status: 200, headers: [("Content-Type", "image/jpeg"), ("Cache-Control", "private, no-cache")], body: .data(jpeg))
        case "api/stems" where reads && parts.count == 2:
            // The stems that the Mac separated for a song, in the format of its stems cache, which the iPhone reads too.
            guard let song = request.query["song"], let path = await shared.libraryFile(song), let stems = StemsCache.url(for: path),
                  FileManager.default.fileExists(atPath: stems.path)
            else { return .notFound }
            return WebLinks.file(await stemsToSend(stems.path, request: request), request: request)
        case "api/sync" where reads && parts.count == 2:
            do {
                let listing = try await Task.detached(priority: .userInitiated) { try WebSync.list() }.value
                return json(listing)
            } catch {
                return .text(error.localizedDescription, status: 409)
            }
        case "api/sync" where reads && id == "file":
            var isFolder: ObjCBool = false
            guard let path = request.query["path"], let url = WebSync.resolve(path), FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder),
                  !isFolder.boolValue
            else { return .notFound }
            return WebLinks.file(url.path, request: request)
        case "api/sync" where request.method == "PUT" && id == "file":
            guard let path = request.headers["x-sync-path"]?.removingPercentEncoding else { return .text("No path", status: 400) }
            let modified = request.headers["x-modified"].flatMap(Double.init)
            // The hash of the file sent, and of the Mac's file that the iPhone's listing saw at the path (`none` for no
            // file), so a file that arrived in part or one that changed on the Mac since is never written over.
            let hash = request.headers["x-content-hash"].flatMap(Self.separationHash)
            let born = request.headers["x-born"].flatMap(Double.init)
            let replaces = request.headers["x-replaces"].flatMap { $0 == "none" ? $0 : Self.separationHash($0) }
            // Only the end of the file, for a Mac that lists the `tail` feature: the Mac has a file that starts with the
            // same bytes, the length and the content hash of which these name, and puts the end after a clone of them.
            let prefix = request.headers["x-prefix"].flatMap(Int64.init)
            let prefixHash = request.headers["x-prefix-hash"].flatMap(Self.separationHash)
            guard prefix == nil || prefixHash != nil && hash != nil else { return .text("The start of the file isn't named", status: 400) }
            // A small file arrives in the request instead of a file of its own; its length must be the one announced.
            var upload = request.bodyFile
            if upload == nil {
                guard request.body.count == Int(request.headers["content-length"] ?? "0") ?? -1 else { return .text("The file didn't arrive whole", status: 400) }
                let folder = Self.uploads.appending(path: Self.randomHex())
                let file = folder.appending(path: "sync-upload")
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try request.body.write(to: file)
                } catch {
                    try? FileManager.default.removeItem(at: folder)
                    return .text(error.localizedDescription, status: 507)
                }
                upload = file
            }
            guard let upload else { return .text("No file", status: 400) }
            do {
                let file = try await Task.detached(priority: .userInitiated) {
                    if let prefix, let prefixHash, let hash {
                        return try WebSync.receiveTail(upload, prefix: prefix, prefixHash: prefixHash, at: path, modified: modified, hash: hash,
                                                       replaces: replaces, born: born)
                    }
                    return try WebSync.receive(upload, at: path, modified: modified, hash: hash, replaces: replaces, born: born)
                }.value
                // The file moved into the Synced folder, and the folder that it arrived in is empty.
                try? FileManager.default.removeItem(at: upload.deletingLastPathComponent())
                return json(file)
            } catch {
                try? FileManager.default.removeItem(at: upload.deletingLastPathComponent())
                return .text(error.localizedDescription, status: 409)
            }
        case "api/sync" where request.method == "POST" && id == "clone":
            // A file that the Mac has under another path, which it clones in place of receiving the same bytes again.
            guard let body = try? JSONDecoder().decode([String: String].self, from: request.body), let path = body["path"],
                  let hash = Self.separationHash(body["hash"])
            else { return .text("No path", status: 400) }
            let replaces = body["replaces"].flatMap { $0 == "none" ? $0 : Self.separationHash($0) }
            let modified = body["modified"].flatMap(Double.init), born = body["born"].flatMap(Double.init)
            do {
                let file = try await Task.detached(priority: .userInitiated) {
                    try WebSync.receiveClone(hash: hash, at: path, modified: modified, replaces: replaces, born: born)
                }.value
                return json(file)
            } catch {
                return .text(error.localizedDescription, status: 409)
            }
        case "api/sync" where reads && id == "folders":
            // The folders of the home folder for the iPhone's folder picker, starting at the home folder.
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let synced = UserDefaults.standard.string(forKey: WebSync.folderKey)
            let path = request.query["path"].flatMap { $0.isEmpty ? nil : $0 }
            do {
                return json(try await Self.bounded { try HomeFolders.list(path, home: home, synced: synced) })
            } catch {
                return .text(error.localizedDescription, status: 409)
            }
        case "api/sync" where reads && id == "size":
            // The size of the synced folder, or of a folder of the home folder that the iPhone may pick, which the iPhone
            // shows before it asks for a sync. `files=1` adds each file's path and size.
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let path = request.query["path"].flatMap { $0.isEmpty ? nil : $0 }
            let files = request.query["files"] == "1"
            do {
                return json(try await Self.bounded(20) {
                    try WebSync.size(of: path.map { try HomeFolders.checkSyncFolder($0, home: home) }, files: files)
                })
            } catch {
                return .text(error.localizedDescription, status: 409)
            }
        case "api/sync" where reads && id == "speed":
            // Bytes that measure the network alone: the iPhone times a few seconds of them before it asks for a sync.
            let count = min(max(Int(request.query["bytes"] ?? "") ?? 0, 0), Self.speedBytesLimit)
            return WebResponse(status: 200, headers: [("Content-Type", "application/octet-stream"), ("Cache-Control", "no-store")],
                               body: .data(Data(count: count)))
        case "api/sync" where request.method == "POST" && id == "folder":
            // The folder picked on the iPhone becomes the Synced folder, as the Two-way sync button makes it in Settings.
            guard let body = try? JSONDecoder().decode([String: String].self, from: request.body), let path = body["path"] else {
                return .text("No folder", status: 400)
            }
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            do {
                let folder = try await Self.bounded { try HomeFolders.checkSyncFolder(path, home: home) }
                await MainActor.run { Preferences.shared.setSyncFolder(folder.path) }
                log.info("remote: the iPhone app picked the synced folder \(folder.lastPathComponent, privacy: .public)")
                return json(["name": folder.lastPathComponent, "path": folder.path])
            } catch {
                return .text(error.localizedDescription, status: 409)
            }
        case "api/sync" where request.method == "POST" && id == "backup":
            // A copy of the Synced folder, before the iPhone replaces its contents with its own files.
            let folders = UserDefaults.standard.stringArray(forKey: "remoteFolders") ?? []
            do {
                let backup = try await Task.detached(priority: .userInitiated) { try WebSync.backup(musicFolders: folders) }.value
                return json(["path": backup.path])
            } catch {
                return .text(error.localizedDescription, status: 409)
            }
        case "api/sync" where request.method == "POST" && id == "delete":
            guard let body = try? JSONDecoder().decode([String: String].self, from: request.body), let path = body["path"] else { return .text("No path", status: 400) }
            let hash = body["hash"]
            do {
                try await Task.detached(priority: .userInitiated) { try WebSync.delete(path, hash: hash) }.value
                // The Synced folder can be one of the folders too, whose listing would still hold the file for a minute.
                await shared.forgetFolderIndex()
                return WebResponse(status: 204)
            } catch {
                return .text(error.localizedDescription, status: 409)
            }
        case "api/sync" where request.method == "POST" && id == "move":
            guard let body = try? JSONDecoder().decode([String: String].self, from: request.body), let from = body["from"], let to = body["to"] else {
                return .text("No path", status: 400)
            }
            let hash = body["hash"]
            // A move after an edit of tags on an iPhone, which the Mac's other iPhones and iPads follow too.
            let tags = body["tags"] == "1"
            do {
                let file = try await Task.detached(priority: .userInitiated) { try WebSync.move(from, to: to, hash: hash, record: tags) }.value
                if tags, let old = WebSync.resolve(from), let new = WebSync.resolve(to) {
                    await MainActor.run { TagEditMac.followed(from: old, to: new) }
                }
                await shared.forgetFolderIndex()
                return json(file)
            } catch {
                return .text(error.localizedDescription, status: 409)
            }
        default:
            return .notFound
        }
        }()
        // What the phone asked for and how it went, without the state, the jobs and the pictures that it asks for all
        // the time, and without the byte ranges of the audio unless one fails.
        let quiet = ["api/state", "api/job", "api/symbol", "api/cover", "api/nowcover", "api/songs", "api/log", "api/hello", "api/library", "api/albumcover", "api/recordings"].contains(route)
            || route.hasPrefix("web/")
        let media = route == "api/song" || route == "api/file" || route == "api/stems" || route == "api/sync"
        if request.method == "POST" && route != "api/log" || media && response.status >= 400 || !quiet && !media && response.status >= 400 {
            log.log(level: response.status >= 400 ? .error : .debug,
                    "remote: \(request.method, privacy: .public) /\(parts.joined(separator: "/"), privacy: .public) \(response.status)\(Self.errorText(response), privacy: .public)")
        }
        return response
    }

    /// Runs `work` on a thread of its own and gives up after `seconds`. Opening a folder like Documents makes macOS ask
    /// for access on the Mac, and the read waits until someone answers there, so the iPhone gets No access instead of
    /// waiting with it. The read finishes on its thread once the question is answered.
    /// The most bytes that one speed measurement of `api/sync/speed` gets.
    nonisolated private static let speedBytesLimit = 32 << 20

    nonisolated private static func bounded<T: Sendable>(_ seconds: Double = 8, _ work: @escaping @Sendable () throws -> T) async throws -> T {
        let once = BoundedOnce()
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result { try work() }
                if once.claim() { continuation.resume(with: result) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
                if once.claim() { continuation.resume(throwing: HomeFolders.Refusal.noAccess) }
            }
        }
    }

    /// The file to send for `path`: packed stems when the file is a stems file and the request asks for `packed=1`, or
    /// the file itself. The packed stems are kept for an hour, for a download that starts again.
    nonisolated private static func stemsToSend(_ path: String, request: WebRequest) async -> String {
        guard request.query["packed"] == "aac" else { return path }
        return await Task.detached(priority: .userInitiated) { () -> String in
            let source = URL(fileURLWithPath: path)
            guard StemsPack.isStems(source) else { return path }
            let fm = FileManager.default
            let attributes = try? fm.attributesOfItem(atPath: path)
            let size = attributes?[.size] as? Int ?? 0
            let date = Int((attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
            let folder = fm.temporaryDirectory.appendingPathComponent("PackedStems", isDirectory: true)
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let target = folder.appendingPathComponent("\(source.deletingPathExtension().lastPathComponent)-\(size)-\(date).stemsaac")
            if fm.fileExists(atPath: target.path) {
                // Dated again, so the cleanup below, for another song, doesn't remove it while it is sent.
                try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: target.path)
                return target.path
            }
            for old in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
                let modified = (try? old.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                if Date().timeIntervalSince(modified) > 3600 { try? fm.removeItem(at: old) }
            }
            let partial = folder.appendingPathComponent(UUID().uuidString + ".partial")
            let start = Date()
            do {
                try StemsPack.pack(source, to: partial)
                try? fm.removeItem(at: target)
                try fm.moveItem(at: partial, to: target)
            } catch {
                try? fm.removeItem(at: partial)
                log.error("remote: the stems couldn't be packed: \(error.localizedDescription, privacy: .public)")
                return path
            }
            let packed = (try? fm.attributesOfItem(atPath: target.path)[.size] as? Int) ?? 0
            log.info("remote: packed \(size / 1_000_000) MB of stems into \(packed / 1_000_000) MB in \(Date().timeIntervalSince(start), format: .fixed(precision: 2)) s")
            return target.path
        }.value
    }

    /// The error of a job or a text answer, for the log.
    nonisolated private static func errorText(_ response: WebResponse) -> String {
        guard case let .data(data) = response.body, data.count < 2000, let text = String(data: data, encoding: .utf8) else { return "" }
        if response.status >= 400 { return ": \(text)" }
        if let range = text.range(of: #""error":"[^"]*""#, options: .regularExpression) { return ", \(text[range])" }
        return ""
    }

    /// What installing the page as an app reads: open to any phone on these addresses, since a browser fetches the
    /// icons and launch screens without its cookies, and they are only Muskey's. The manifest names the Mac and carries
    /// the key only for a paired phone.
    nonisolated private static func appRoute(_ request: WebRequest, parts: [String], key: String) -> WebResponse? {
        guard request.method == "GET" || request.method == "HEAD", (1 ... 2).contains(parts.count) else { return nil }
        let name = parts.joined(separator: "/")
        let immutable = ("Cache-Control", "public, max-age=31536000, immutable")
        switch name {
        case "manifest.webmanifest":
            let paired = same(cookieValue(request) ?? "", key)
            let data = WebApp.manifest(name: paired ? "Muskey · \(macName)" : "Muskey", startURL: paired ? "/pair/\(key)" : "/")
            return WebResponse(status: 200, headers: [("Content-Type", "application/manifest+json"), ("Cache-Control", "no-store")], body: .data(data))
        case "sw.js":
            // Checked on every visit, so a new version replaces the old one's cache.
            return WebResponse(status: 200, headers: [("Content-Type", "text/javascript; charset=utf-8"), ("Cache-Control", "no-cache")],
                               body: .data(Data(WebApp.serviceWorker.utf8)))
        case "offline":
            var response = page(html: Data(WebApp.offlinePage.utf8))
            response.headers.removeAll { $0.0 == "Cache-Control" }
            response.headers.append(("Cache-Control", "no-cache"))
            return response
        default:
            break
        }
        let art = WebAppArt.shared
        let image: Data?
        switch name {
        case "favicon.ico", "favicon.png": image = art.icon(size: 64, margin: 0.04)
        case "apple-touch-icon.png", "apple-touch-icon-precomposed.png": image = art.fullBleed(size: 180)
        case "icon-192.png": image = art.icon(size: 192)
        case "icon-512.png": image = art.icon(size: 512)
        case "icon-maskable-512.png": image = art.maskable(size: 512)
        default:
            guard parts.count == 2, parts[0] == "splash", parts[1].hasSuffix(".png"),
                  let spec = WebApp.splashSpec(String(parts[1].dropLast(".png".count)))
            else { return nil }
            image = art.splash(width: spec.width, height: spec.height, dark: spec.dark)
        }
        guard let image else { return .notFound }
        let caching = request.query["v"] == nil ? ("Cache-Control", "public, max-age=86400") : immutable
        return WebResponse(status: 200, headers: [("Content-Type", "image/png"), caching], body: .data(image))
    }

    /// The name of this Mac, for the installed app's name.
    /// Settings > Remote > Hide HUD for phone actions: the HUD stays hidden on the Mac while a request from the phone runs.
    nonisolated static var headless: Bool? { UserDefaults.standard.bool(forKey: "remoteHeadless") ? true : nil }
    nonisolated private static let macName = Host.current().localizedName ?? "Mac"

    /// The place in the head of remote.html for Safari's Smart App Banner, which offers Muskey for iPhone and iPad once
    /// the App Store lists it. The pairing page has no marker, so it never shows the banner.
    nonisolated private static let appStoreMarker = "<!-- app store -->"
    nonisolated private static var appStoreBanner: String {
        guard let listing = AppStoreLink.current, AppStoreLookup.isID(listing.id) else { return "" }
        return #"<meta name="apple-itunes-app" content="app-id=\#(listing.id)">"#
    }

    nonisolated private static func page(_ name: String) -> WebResponse {
        guard let url = Bundle.main.url(forResource: name, withExtension: "html", subdirectory: "Web"), var data = try? Data(contentsOf: url) else {
            return .notFound
        }
        if var html = String(data: data, encoding: .utf8), html.contains("<!-- app -->") || html.contains(appStoreMarker) {
            html = html.replacingOccurrences(of: "<!-- app -->", with: WebApp.head)
            html = html.replacingOccurrences(of: appStoreMarker, with: appStoreBanner)
            data = Data(html.utf8)
        }
        return page(html: data)
    }

    nonisolated private static func page(html data: Data) -> WebResponse {
        return WebResponse(status: 200, headers: [
            ("Content-Type", "text/html; charset=utf-8"),
            ("Cache-Control", "no-store"),
            ("X-Frame-Options", "DENY"),
            ("Referrer-Policy", "no-referrer"),
            ("Content-Security-Policy", "default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; media-src 'self'; connect-src 'self'; frame-ancestors 'none'"),
        ], body: .data(data))
    }

    nonisolated private static func json(_ value: some Encodable) -> WebResponse {
        guard let data = try? JSONEncoder().encode(value) else { return .text("Unencodable", status: 500) }
        return WebResponse(status: 200, headers: [("Content-Type", "application/json"), ("Cache-Control", "no-store")], body: .data(data))
    }

    /// The lyrics lookups that the iPhone asks for, apart from the HUD's, which keeps its answers for the song that plays.
    nonisolated private static let lyricsFinder = LyricsFinder()

    /// `GET /api/lyrics`: the lines that the lookup found for a song, and their timing.
    struct WebLyrics: Encodable {
        struct Line: Encodable {
            let time: Double
            let text: String
        }

        /// `found`, `instrumental`, `notFound` or `failed`.
        let kind: String
        var lines: [Line]? = nil
        var synced: Bool? = nil
        var otherVersion: Bool? = nil

        init(_ answer: LyricsAnswer) {
            switch answer {
            case let .found(lyrics):
                kind = "found"
                lines = lyrics.lines.map { Line(time: $0.time, text: $0.text) }
                synced = lyrics.timing == .synced
                otherVersion = lyrics.otherVersion
            case .instrumental: kind = "instrumental"
            case .notFound: kind = "notFound"
            default: kind = "failed"
            }
        }
    }

    // MARK: Songs

    struct WebSong: Encodable {
        let id: String
        let title: String
        let artist: String?
        /// Like `Em` or `F#`.
        let key: String?
        let bpm: Double?
        let duration: Double?
        let cover: Bool
    }

    /// A link to read or to play, or the links of a playlist's songs to play one after the other. In `file` mode the
    /// iPhone app gets the song's file, named by the title, artist and album when they are given.
    struct WebOpen: Decodable {
        var link: String?
        var links: [String]?
        var mode: String?
        var title: String?
        var artist: String?
        var album: String?
        var cover: String?
        /// The page of the song that a phone downloads, like its Spotify page for a song that downloads from a search,
        /// and the link of its album or playlist, which the file keeps.
        var source: String?
        var albumSource: String?
    }

    /// The song that plays, its album and its artist, for Open in on the page.
    func nowSubjects() async -> [LinkSubject] {
        guard let state = state(), let title = state.title, !title.isEmpty else { return [] }
        var source: SourceLinks.Pair?
        if let file = state.file { source = await SourceLinkFiles.shared.read(file) }
        return OpenIn.song(title, artist: state.artist, album: state.album, duration: state.duration, source: source?.song, albumSource: source?.album)
    }

    /// A change to the song that plays on the Mac: a key like `+2` or `Am`, a speed and the instruments to play.
    struct WebLive: Decodable {
        var key: String?
        var speed: Double?
        var stems: [String]?
        /// Lock Key, Lock Tempo and Lock Instruments, which change at once and wait for nothing.
        var keepKey: Bool?
        var keepTempo: Bool?
        var keepInstruments: Bool?
    }

    /// What the page sends to play a song or write it with changes.
    struct WebAction: Decodable {
        var song: String
        /// Semitones like `+2`.
        var key: String?
        var stems: [String]?
        var speed: Double?
        var from: Double?
        var to: Double?
        var notes: String?
        /// m4a for the changed song, json for its notes.
        var format: String?
        /// The iPhone app sets the key, the tempo and the instruments of the song itself, so the Mac's Lock Key, Lock
        /// Tempo and Lock Instruments leave the song alone.
        var ownChanges: Bool?
    }

    /// A job as the page reads it: the file is named by the job, never by its path.
    /// `POST /api/notes`, `/api/lyrics` and `/api/instruments`: the song by its id or by the hash of a song that the
    /// iPhone sent, and the instrument and part, the lines of lyrics, `write` for lyrics written by Whisper, or the
    /// length of each window for instruments.
    struct WebWork: Decodable {
        let song: String?
        let hash: String?
        let stem: String?
        let from: Double?
        let to: Double?
        let lines: [String]?
        let write: Bool?
        let window: Double?
    }

    /// `POST /api/key`: the key and tempo of a song, nil when a listen found none.
    struct WebKey: Encodable {
        let key: String?
        let bpm: Double?
        /// How the song sounds (`SongSound.text`), once it was measured.
        var sound: String?
    }

    /// A preset as the web remote draws it.
    struct WebPreset: Encodable {
        let id: String
        let name: String
        /// Changes with its cover, for the page's cache of `/api/presets/cover`.
        let cover: String

        init(_ preset: SongPreset) {
            id = preset.id
            name = preset.name
            cover = PresetCover.Look(preset).key
        }
    }

    /// `GET /api/analyze`: how far the Mac got with measuring its library.
    struct WebAnalyze: Encodable {
        let installed: Bool
        let modelSize: Int
        let running: Bool
        let done: Int
        let total: Int

        @MainActor static var now: WebAnalyze {
            let analyzer = LibraryAnalyzer.shared
            return WebAnalyze(installed: SongListener.installed, modelSize: HostedModel.songSound.size, running: analyzer.running || analyzer.waitsForModel,
                              done: analyzer.progress?.done ?? 0, total: analyzer.progress?.total ?? 0)
        }
    }

    /// `GET /api/accurate`: the accurate separation of this Mac, for the iPhone app.
    struct WebAccurate: Encodable {
        struct Job: Encodable {
            var song: String?
            var hash: String?
            let name: String
            let state: String
            let progress: Double
            let secondsLeft: Double?
            let started: Double
            let error: String?
            /// The song's file on the Mac, which only names the song.
            var path: String?
            /// The job separates the song that Muskey Player plays, which the web remote shows.
            var playing: Bool?

            private enum CodingKeys: String, CodingKey { case song, hash, name, state, progress, secondsLeft, started, error, playing }
        }

        /// The Mac has the model and the memory for it.
        let installed: Bool
        /// The Mac has the memory for the model, which it downloads at the first separation when it isn't installed.
        let supported: Bool
        /// The size of the model's download in bytes, while the Mac can run the separation but doesn't have the model.
        let modelSize: Int?
        let secondsPerSecond: Double
        var job: Job?
        var error: String?
    }

    /// A song that the iPhone or the web remote asked to separate before the Mac had the accurate model: the Mac
    /// downloads the model, and the separation starts once it is installed. Until then the song shows as a job in the
    /// `model` state, with the download's progress.
    struct AccurateModelWait {
        let path: String
        let name: String
        let song: String?
        let hash: String?
        let started: Date
    }

    @MainActor static var accurateModelWait: AccurateModelWait?

    @MainActor static func accurateStatus(error: String? = nil) -> WebAccurate {
        let accurate = AccurateSeparation.shared
        let playing = shared.playingFile()
        var job = accurate.job.map { job in
            WebAccurate.Job(song: job.song, hash: job.hash, name: job.name, state: job.state.rawValue,
                            progress: job.state == .done ? 1 : accurate.fraction, secondsLeft: accurate.secondsLeft,
                            started: job.started.timeIntervalSince1970, error: job.error, path: job.path, playing: job.path == playing ? true : nil)
        }
        if let wait = accurateModelWait {
            let download = ModelDownload.accurate
            let progress = switch download.state {
            case let .downloading(fraction): fraction
            case .installing: 1.0
            case .idle, .failed: 0.0
            }
            let failed = download.state == .failed
            job = WebAccurate.Job(song: wait.song, hash: wait.hash, name: wait.name, state: failed ? "failed" : "model", progress: progress,
                                  secondsLeft: nil, started: wait.started.timeIntervalSince1970,
                                  error: failed ? "The accurate separation model didn't download" : nil, path: wait.path,
                                  playing: wait.path == playing ? true : nil)
        }
        let supported = AccurateModel.supported, installed = AccurateModel.installed
        return WebAccurate(installed: installed && supported, supported: supported, modelSize: supported && !installed ? ModelDownload.accurate.size : nil,
                           secondsPerSecond: AccurateSeparation.secondsPerSecond, job: job, error: error)
    }

    /// The model isn't installed: the Mac downloads it, and separates the song once it is installed. The iPhone and the
    /// web remote asked already, with the size of the download in the question. The second value is true while another
    /// song waits for the model.
    @MainActor private static func waitForAccurateModel(_ path: String, name: String, song: String?, hash: String?) -> (WebAccurate, Bool) {
        let download = ModelDownload.accurate
        if let wait = accurateModelWait, wait.path != path, download.state != .failed { return (accurateStatus(error: "busy"), true) }
        accurateModelWait = AccurateModelWait(path: path, name: name, song: song, hash: hash, started: Date())
        let before = download.onInstalled
        download.onInstalled = {
            before()
            guard let wait = accurateModelWait else { return }
            accurateModelWait = nil
            _ = startAccurate(wait.path, name: wait.name, song: wait.song, hash: wait.hash)
        }
        log.info("remote: a phone starts an accurate separation, downloading the model first")
        download.start()
        return (accurateStatus(), false)
    }

    /// Stop while the Mac downloads the model for a separation that the iPhone or the web remote asked for.
    @MainActor static func stopAccurateModelWait() {
        guard accurateModelWait != nil else { return }
        accurateModelWait = nil
        ModelDownload.accurate.cancel()
    }

    /// Starts the accurate separation, or gives the one that runs for this song, or the song's stems that are done. The
    /// second value is true while another song is separated.
    @MainActor private static func startAccurate(_ path: String, name: String, song: String?, hash: String?) -> (WebAccurate, Bool) {
        let accurate = AccurateSeparation.shared
        if let url = StemsCache.accurateURL(for: path), FileManager.default.fileExists(atPath: url.path) {
            var status = accurateStatus()
            status.job = WebAccurate.Job(song: song, hash: hash, name: name, state: "done", progress: 1, secondsLeft: nil,
                                         started: Date().timeIntervalSince1970, error: nil, path: path,
                                         playing: path == shared.playingFile() ? true : nil)
            return (status, false)
        }
        // One separation at a time, also while it is paused. A paused one of the same song goes on.
        if let held = accurate.heldPath {
            guard held == path else { return (accurateStatus(error: "busy"), true) }
            if accurate.paused { accurate.resume() }
            return (accurateStatus(), false)
        }
        log.info("remote: a phone starts an accurate separation")
        accurate.start(path, name: name, song: song, hash: hash)
        return (accurateStatus(), false)
    }

    /// Names the song of a job that Muskey on the Mac started for the iPhone app: by the hash of a song that the iPhone
    /// sent, or by its ID in the music folders.
    nonisolated private static func namingSong(_ status: WebAccurate) async -> WebAccurate {
        guard var job = status.job, job.song == nil, job.hash == nil, let path = job.path else { return status }
        let folder = URL(fileURLWithPath: path).deletingLastPathComponent()
        if folder.deletingLastPathComponent().path == uploads.path, folder.lastPathComponent.hasPrefix("separate-") {
            job.hash = String(folder.lastPathComponent.dropFirst("separate-".count))
        } else {
            let index = await shared.folderIndex()
            job.song = index.songs.first { $0.url.path == path }?.id
        }
        var status = status
        status.job = job
        return status
    }

    struct WebJob: Encodable {
        let error: String?
        let message: String?
        let job: String?
        let step: String?
        let progress: Double?
        let done: Bool
        let file: String?

        init(_ response: CLIResponse) {
            error = response.error
            message = response.message
            job = response.job
            step = response.step
            progress = response.progress
            done = response.done
            file = response.output != nil ? response.job.map { "/api/file/\($0)" } : nil
        }
    }

    /// An ID that stays the same for a song from one list to the next.
    nonisolated private static func id(_ url: URL) -> String {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in url.absoluteString.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100_0000_01B3
        }
        return String(hash, radix: 16)
    }

    private func songs() async -> [(song: WebSong, item: QueueItem)] {
        let items = await recents().filter { $0.folder != $0.url }
        // Songs that played too briefly for a key get the one that Analyze found since.
        let found = await WebLibrary.shared.analysedKeys(items.filter { $0.key == nil }.compactMap { $0.file?.path })
        return items.map { item in
            let analysed = item.key == nil ? item.file.flatMap { found[$0.path] } : nil
            return (WebSong(id: Self.id(item.url), title: item.title, artist: item.artist, key: item.key?.code ?? analysed?.key,
                            bpm: item.bpm ?? analysed?.bpm, duration: item.duration, cover: item.artwork != nil), item)
        }
    }

    /// A song of Recents or of the music folders by its ID, for Open in.
    func queueItem(_ id: String) async -> QueueItem? { await item(id) }

    private func item(_ id: String) async -> QueueItem? {
        if let item = await songs().first(where: { $0.song.id == id })?.item { return item }
        let index = await folderIndex()
        guard let song = index.songIDs[id] else { return nil }
        return QueueItem(url: index.songs[song].url, cached: nil)
    }

    // MARK: Files on the Mac

    struct WebFile: Encodable {
        let id: String
        let title: String
        let folder: String
    }

    struct WebFiles: Encodable {
        /// Settings > Library > Music folders names no folder.
        let folders: Int
        let files: [WebFile]
        /// More files matched than the list holds.
        let more: Bool
    }

    struct WebFolderRow: Encodable {
        let id: String
        let name: String
        /// The songs in the folder and in the folders inside it.
        let count: Int
    }

    /// A music folder of Settings > Library or a folder inside one, or the top of the Files screen (`name` nil): the folders
    /// in it that hold songs, its songs, and at the top, the newest songs.
    struct WebFolder: Encodable {
        /// Settings > Library > Music folders names no folder.
        let folders: Int
        let name: String?
        let subfolders: [WebFolderRow]
        let files: [WebFile]
        let recent: [WebFile]
        /// More songs are in the folder than the list holds.
        let more: Bool
    }

    private var index: (folders: [String], at: Date, value: FolderIndex)?
    private var indexing: (folders: [String], task: Task<FolderIndex, Never>)?

    /// The file of a song of the folders, by its ID, for the iPhone app.
    // MARK: Tags

    /// The most songs that one request of the tag editor reads or writes.
    nonisolated static let tagLimit = 1000

    struct WebTagEdit: Decodable {
        struct Group: Decodable {
            let songs: [String]
            var set: TagEdit.Change?
        }

        var songs: [String]?
        var set: TagEdit.Change?
        /// The fields go to every song as one change of the whole album.
        var album: Bool?
        /// A change for each set of songs, all written as one step of Undo.
        var edits: [Group]?
        /// The songs in their new order, numbered 1…n with n as the count, in the same step.
        var order: [String]?

        var groups: [Group] { edits ?? songs.map { [Group(songs: $0, set: set)] } ?? [] }

        /// Every song of the request, once.
        var ids: [String] {
            var seen = Set<String>()
            return (groups.flatMap(\.songs) + (order ?? [])).filter { seen.insert($0).inserted }
        }
    }

    /// An artist of the music folders, with the number of songs that name it, as `GET /api/artists` sends it.
    struct WebArtist: Encodable {
        let name: String
        let songs: Int
    }

    /// The artists of the music folders, most songs first, in the order that `LibraryCompletion` completes them. Songs
    /// without an artist tag are left out, since their artist is their folder's name.
    func artists() async -> [WebArtist] {
        let index = await folderIndex()
        let names = await WebLibrary.shared.albumTags(index).tags.compactMap { $0?.artist }
        return await Task.detached(priority: .userInitiated) {
            LibraryCompletion(counting: names).entries.map { WebArtist(name: $0.name, songs: $0.count) }
        }.value
    }

    struct WebTags: Encodable {
        struct Song: Encodable {
            let id: String
            let tags: TagEdit.Tags?
            let error: String?
            /// The only song of its album in the library, which the tag editor offers Single, Live and Album for, and
            /// where it goes without a mark: Single, or Live for a live title or album.
            var alone: Bool? = nil
            var lone: AlbumShelfMark? = nil
        }

        let songs: [Song]
        let canUndo: Bool
        /// The songs are the songs of one playlist, whose Release menu shows Playlist and can't be changed.
        var playlist: Bool? = nil
        /// An album or a shelf can take a picture of its own (`TagEdit.Change.albumPicture`), which an older Mac ignores.
        var pictures = true
        /// The songs are all of one artist's Singles or Live, whose songs these are, in the shelf's order.
        var shelf: [Song]?
        /// Every song of the album that the songs belong to, in track order, when they are several songs of one album
        /// in one folder. The web remote's track order numbers the whole album.
        var album: [Song]?
    }

    /// What a save or an undo did: each song written with its id from before and after a move, and each song left alone.
    struct WebTagResult: Encodable {
        struct Done: Encodable {
            let id: String
            let newID: String
            let tags: TagEdit.Tags
        }

        struct Failed: Encodable {
            let id: String
            let error: String
        }

        let done: [Done]
        let failed: [Failed]
        let canUndo: Bool
    }

    /// Take Out of Playlist and Add to Playlist from the iPhone.
    struct WebPlaylistSongs: Decodable {
        var songs: [String]
        var from: String?
        var to: String?
        /// Move to Playlist: the songs added to `to` leave where they were.
        var move: Bool?
    }

    /// What the pill on the iPhone says afterwards, and how many songs went where.
    struct WebPlaylistSongsResult: Encodable {
        var text: String
        var moved: Int
        var already: Int
        var failed: Int
    }

    struct WebClean: Decodable {
        var title: String?
        var artist: String?
        var song: String?
        /// Several songs to clean up at once, for the wand of an album's list.
        var songs: [WebClean]?
    }

    struct WebCleaned: Encodable {
        struct Song: Encodable {
            var title: String
            var artist: String?
        }

        var available: Bool
        var title: String?
        var artist: String?
        var songs: [Song?]?
    }

    func cleanTags(_ body: WebClean) async -> WebCleaned {
        let asked = body.songs ?? [body]
        let ids = asked.compactMap(\.song)
        let files = ids.isEmpty ? [:] : await tagFiles(ids)
        let answers = await TagSuggest.cleaned(asked.map { TagSuggest.Typed(title: $0.title ?? "", artist: $0.artist, file: $0.song.flatMap { files[$0] }) })
        guard body.songs == nil else {
            return WebCleaned(available: TagSuggest.canClean, songs: answers.map { $0.map { WebCleaned.Song(title: $0.title, artist: $0.artist) } })
        }
        return WebCleaned(available: TagSuggest.canClean, title: answers.first??.title, artist: answers.first??.artist)
    }

    struct WebSuggestion: Encodable {
        let source: String
        let set: TagEdit.Change
        let cover: String?
        let score: Double?
    }

    /// The files of songs of Recent songs and of Files, by their ids. A link plays from its download.
    /// Takes songs of the music folders out of their playlist album, or adds or moves them to one, as the vinyl
    /// cabinet's menu does.
    func movePlaylistSongs(_ body: WebPlaylistSongs) async -> WebPlaylistSongsResult {
        let files = await tagFiles(body.songs)
        let urls = body.songs.compactMap { files[$0] }
        let missing = body.songs.count - urls.count
        let index = await folderIndex()
        let read = await WebLibrary.shared.albumTags(index)
        let albums = await Task.detached(priority: .userInitiated) { MacAlbums.group(index, tags: read.tags) }.value
        let paths = Set(urls.map { $0.standardizedFileURL.path })
        let action: PlaylistSongs.Action = body.to == nil ? .takeOut : body.move == true ? .move : .add
        // The iPhone names a playlist by its link, since its albums have ids of their own, and the Mac's by its id.
        func named(_ album: MacAlbum, _ key: String?) -> Bool {
            guard let key, MacPlaylistSongs.isPlaylist(album) else { return false }
            if album.id == key { return true }
            guard let id = PlaylistFeed.playlistID(of: key) else { return false }
            return album.source.flatMap(PlaylistFeed.playlistID(of:)) == id
        }
        let playlist = if let to = body.to {
            albums.first { named($0, to) }
        } else {
            albums.first { named($0, body.from) && $0.songs.contains { paths.contains($0.url.standardizedFileURL.path) } }
                ?? albums.first { MacPlaylistSongs.isPlaylist($0) && $0.songs.contains { paths.contains($0.url.standardizedFileURL.path) } }
        }
        guard let playlist, MacPlaylistSongs.isPlaylist(playlist), !urls.isEmpty else {
            let failed = PlaylistSongs.failed(body.songs.count, action: action, playlist: playlist?.title ?? "the playlist")
            return WebPlaylistSongsResult(text: failed, moved: 0, already: 0, failed: body.songs.count)
        }
        let outcome = switch action {
        case .takeOut: await MacPlaylistSongs.takeOut(urls, of: playlist, library: albums)
        case .add: await MacPlaylistSongs.add(urls, to: playlist)
        case .move: await MacPlaylistSongs.move(urls, to: playlist, library: albums)
        }
        let failed = outcome.failed + missing
        let moved = outcome.files.count
        let text: String
        if moved == 0, outcome.already > 0 {
            text = "Already in \(PlaylistSongs.quotedSong(playlist.title))"
        } else if moved == 0 {
            text = PlaylistSongs.failed(failed, action: action, playlist: playlist.title)
        } else {
            let done = PlaylistSongs.done(moved, name: nil, action: action, playlist: playlist.title)
            text = failed > 0 ? done + ", \(failed) failed" : done
        }
        log.info("remote: \(moved) songs of a playlist from the iPhone: \(action.rawValue, privacy: .public)")
        return WebPlaylistSongsResult(text: text, moved: moved, already: outcome.already, failed: failed)
    }

    private func tagFiles(_ ids: [String]) async -> [String: URL] {
        let recent = await songs()
        let index = await folderIndex()
        var files: [String: URL] = [:]
        for id in ids {
            let file = recent.first { $0.song.id == id }?.item.file ?? index.songIDs[id].map { index.songs[$0].url }
            if let file, FileManager.default.fileExists(atPath: file.path) { files[id] = file }
        }
        return files
    }

    func readFileWaveform() async -> SongWaveform? { await fileWaveform() }

    /// The waveform of a song of the folders, read from its file once and then kept with the HUD's waveforms.
    func libraryWaveform(_ song: String) async -> SongWaveform? {
        guard let path = await libraryFile(song), let key = WaveformStore.key(file: path) else { return nil }
        if let kept = WaveformStore.load(key) { return kept }
        guard let waveform = await WaveformReader.read(URL(fileURLWithPath: path)) else { return nil }
        WaveformStore.save(waveform, as: key)
        return waveform
    }

    func tags(_ ids: [String]) async -> WebTags {
        let files = await tagFiles(ids)
        var songs: [WebTags.Song] = []
        for id in ids {
            guard let url = files[id] else {
                songs.append(.init(id: id, tags: nil, error: "Not on the Mac"))
                continue
            }
            songs.append(await tagSong(id, url))
        }
        // One song that is the only one of its album gets Single, Live and Album.
        if songs.count == 1, let url = files[songs[0].id], let tags = songs[0].tags {
            let index = await folderIndex()
            if !MacAlbums.alone([url], index: index, tags: await WebLibrary.shared.albumTags(index).tags).isEmpty {
                songs[0].alone = true
                songs[0].lone = AlbumShelves.lone(AlbumShelves.Entry(title: tags.title ?? "", artist: tags.artist ?? "", album: tags.album,
                                                                     track: tags.track ?? 0, tagged: true))
            }
        }
        var answer = WebTags(songs: songs, canUndo: await TagEdit.canUndo)
        let read = songs.compactMap(\.tags)
        if !read.isEmpty, PlaylistSongs.arePlaylist(read.map(\.albumLink)) { answer.playlist = true }
        answer.shelf = await shelfSongs(of: songs, files: files)
        answer.album = await albumSongs(of: songs, files: files)
        return answer
    }

    struct WebCovers: Encodable {
        let id: String
        let songs: [String]
    }

    func differentCovers(_ ids: [String]) async -> [WebCovers] {
        let files = await tagFiles(ids)
        let found = await CoverPrint.groups(ids.compactMap { id in files[id].map { (id, $0) } }) { await TagEdit.cover(of: $0) }
        return found.map { WebCovers(id: $0.ids[0], songs: $0.ids) }
    }

    /// Every song of the artist's Singles or Live that holds all of `songs`, when they are several. Nil when they aren't
    /// on one shelf.
    private func shelfSongs(of songs: [WebTags.Song], files: [String: URL]) async -> [WebTags.Song]? {
        guard songs.count > 1 else { return nil }
        let paths = Set(songs.compactMap { files[$0.id].map { TagEdit.resolved($0).path } })
        guard paths.count == songs.count else { return nil }
        let index = await folderIndex()
        let albums = MacAlbums.group(index, tags: await WebLibrary.shared.albumTags(index).tags)
        guard let shelf = albums.first(where: { $0.shelf != nil && paths.isSubset(of: $0.urls.map { TagEdit.resolved($0).path }) }),
              shelf.songs.count <= Self.tagLimit else { return nil }
        let ids = Dictionary(index.songs.map { ($0.url.path, $0.id) }, uniquingKeysWith: { a, _ in a })
        var found: [WebTags.Song] = []
        for url in shelf.urls { if let id = ids[url.path] { found.append(await tagSong(id, url)) } }
        return found
    }

    private func tagSong(_ id: String, _ url: URL) async -> WebTags.Song {
        do {
            let tags = try await TagEdit.read(url)
            let refused = TagEdit.writable.contains(tags.format) ? TagEdit.Failure.protected : TagEdit.Failure.format(tags.format.uppercased())
            return .init(id: id, tags: tags, error: tags.editable ? nil : refused.message)
        } catch {
            return .init(id: id, tags: nil, error: (error as? TagEdit.Failure)?.message ?? TagEdit.Failure.unreadable.message)
        }
    }

    /// The songs of the music folders that sit in the folder of `songs` with the same album, when `songs` are several
    /// songs of one album in one folder, in disc and track order. Nil when the album has no other songs there.
    private func albumSongs(of songs: [WebTags.Song], files: [String: URL]) async -> [WebTags.Song]? {
        let picked = songs.compactMap { song in song.tags.map { (song.id, $0) } }
        guard picked.count > 1, picked.count == songs.count, let album = picked.first?.1.album, !album.isEmpty,
              picked.allSatisfy({ $0.1.album == album && $0.1.albumArtist == picked[0].1.albumArtist })
        else { return nil }
        let urls = picked.compactMap { files[$0.0] }
        guard Set(urls.map { TagEdit.resolved($0).deletingLastPathComponent().path }).count == 1 else { return nil }
        // The folder as the walk of the music folders spells it, and as macOS resolves it.
        let folders = Set(urls.flatMap { [$0.deletingLastPathComponent().path, TagEdit.resolved($0).deletingLastPathComponent().path] })
        let index = await folderIndex()
        let siblings = index.songs.filter { folders.contains($0.url.deletingLastPathComponent().path) }
        guard siblings.count > picked.count, siblings.count <= Self.tagLimit else { return nil }
        var found: [WebTags.Song] = []
        for song in siblings {
            let read = await tagSong(song.id, song.url)
            guard let tags = read.tags, tags.editable, tags.album == album, tags.albumArtist == picked[0].1.albumArtist else { continue }
            found.append(read)
        }
        guard found.count > picked.count else { return nil }
        return found.sorted { ($0.tags?.disc ?? 1, $0.tags?.track ?? Int.max) < ($1.tags?.disc ?? 1, $1.tags?.track ?? Int.max) }
    }

    func editTags(_ body: WebTagEdit) async -> WebTagResult {
        let ids = body.ids
        let files = await tagFiles(ids)
        // A song in several sets, or in a set and the order, gets the fields of each, so the request is one step of Undo.
        // Songs are matched by their resolved path, since Recent songs and the music folders can spell one file two ways.
        var changes: [String: TagEdit.Change] = [:]
        var urls: [URL] = []
        func add(_ url: URL, _ change: TagEdit.Change) {
            let path = TagEdit.resolved(url).path
            if let old = changes[path] { changes[path] = Self.merged(old, change) } else {
                changes[path] = change
                urls.append(url)
            }
        }
        for group in body.groups {
            var change = group.set ?? TagEdit.Change()
            if let cover = change.cover, !cover.isEmpty {
                guard let jpeg = TagEdit.cover(from: cover) else {
                    return WebTagResult(done: [], failed: ids.map { .init(id: $0, error: "That image can't be read") }, canUndo: await TagEdit.canUndo)
                }
                change.cover = jpeg
            }
            if let picture = change.albumPicture, !picture.isEmpty {
                guard let jpeg = TagEdit.cover(from: picture) else {
                    return WebTagResult(done: [], failed: ids.map { .init(id: $0, error: "That image can't be read") }, canUndo: await TagEdit.canUndo)
                }
                change.albumPicture = jpeg
            }
            for id in group.songs { if let url = files[id] { add(url, change) } }
        }
        if let order = body.order {
            for edit in TagEdit.order(order.compactMap { files[$0] }) { add(edit.url, edit.change) }
        }
        let result = await TagEdit.apply(urls.compactMap { url in changes[TagEdit.resolved(url).path].map { TagEdit.Edit(url: url, change: $0) } })
        return await tagAnswer(result, files: files, missing: ids.filter { files[$0] == nil })
    }

    /// The fields of `change` over those of `base`.
    static func merged(_ base: TagEdit.Change, _ change: TagEdit.Change) -> TagEdit.Change {
        var out = base
        out.title = change.title ?? base.title
        out.artist = change.artist ?? base.artist
        out.albumArtist = change.albumArtist ?? base.albumArtist
        out.album = change.album ?? base.album
        out.track = change.track ?? base.track
        out.trackCount = change.trackCount ?? base.trackCount
        out.disc = change.disc ?? base.disc
        out.discCount = change.discCount ?? base.discCount
        out.year = change.year ?? base.year
        out.genre = change.genre ?? base.genre
        out.link = change.link ?? base.link
        out.shelf = change.shelf ?? base.shelf
        out.lyricsTiming = change.lyricsTiming ?? base.lyricsTiming
        out.albumCover = change.albumCover ?? base.albumCover
        out.shelfCover = change.shelfCover ?? base.shelfCover
        out.albumPicture = change.albumPicture ?? base.albumPicture
        out.cover = change.cover ?? base.cover
        return out
    }

    func orderTags(_ ids: [String]) async -> WebTagResult {
        let files = await tagFiles(ids)
        let result = await TagEdit.apply(TagEdit.order(ids.compactMap { files[$0] }))
        return await tagAnswer(result, files: files, missing: ids.filter { files[$0] == nil })
    }

    func undoTags() async -> WebTagResult {
        guard let result = await TagEdit.undo() else { return WebTagResult(done: [], failed: [], canUndo: false) }
        return await tagAnswer(result, files: [:], missing: [])
    }

    func suggestTags(_ id: String) async -> [WebSuggestion] {
        guard let url = await tagFiles([id])[id], let tags = try? await TagEdit.read(url) else { return [] }
        // Noiseblend is asked only with Noiseblend integration on, as for keys.
        let quick = await TagSuggest.suggest(for: url, tags: tags, online: Preferences.shared.onlineKeys)
        let found = await TagSuggest.addingModel(quick, for: url, tags: tags, page: nil)
        return found.map { WebSuggestion(source: $0.source.rawValue, set: $0.change, cover: $0.cover?.absoluteString, score: $0.score) }
    }

    /// The ids of the songs that a save wrote, before and after a move. Ids hash the file's address, so a moved song
    /// gets a new one.
    private func tagAnswer(_ result: TagEdit.Result, files: [String: URL], missing: [String]) async -> WebTagResult {
        var byPath: [String: String] = [:]
        for (id, url) in files {
            byPath[url.path] = id
            byPath[TagEdit.resolved(url).path] = id
        }
        let done = result.done.map { item in
            WebTagResult.Done(id: byPath[item.from.path] ?? Self.id(item.from), newID: Self.id(URL(fileURLWithPath: item.to.path)), tags: item.after)
        }
        let failed = result.failed.map { item in
            WebTagResult.Failed(id: byPath[item.url.path] ?? byPath[TagEdit.resolved(item.url).path] ?? Self.id(item.url), error: item.failure.message)
        } + missing.map { WebTagResult.Failed(id: $0, error: "Not on the Mac") }
        return WebTagResult(done: done, failed: failed, canUndo: await TagEdit.canUndo)
    }

    func libraryFile(_ id: String) async -> String? {
        let index = await folderIndex()
        guard let song = index.songIDs[id], FileManager.default.fileExists(atPath: index.songs[song].url.path) else { return nil }
        return index.songs[song].url.path
    }

    /// The songs of the music folders in Settings > Library, walked again for a new list of folders, which is waited for, and
    /// after a minute, which keeps the old index until the walk is done.
    func folderIndex() async -> FolderIndex {
        let folders = UserDefaults.standard.stringArray(forKey: "remoteFolders") ?? []
        if let index, index.folders == folders {
            if Date().timeIntervalSince(index.at) > 60 { reindex(folders) }
            return index.value
        }
        return await reindex(folders).value
    }

    /// Bumped when songs of the folders move to the Trash, so a walk that started before can't list them again.
    private var indexGeneration = 0

    /// The next request for the songs walks the folders again, after the iPhone app moved some of them.
    func forgetFolderIndex() {
        index = nil
        indexing = nil
        indexGeneration += 1
    }

    /// The covers of songs changed, after an edit of their tags.
    func forgetCovers() {
        covers.removeAll()
    }

    /// Takes a folder out of Settings > Library for the iPhone app, by its name in the listing, and gives the names of
    /// the folders left. Nil when no folder has that name. The folder and its files stay where they are.
    func unshare(_ name: String) async -> [String]? {
        let index = await folderIndex()
        guard let root = WebLibrary.roots(of: index).first(where: { $0.name == name }) else { return nil }
        let prefs = Preferences.shared
        let before = prefs.remoteFolders
        prefs.remoteFolders.removeAll { realPath($0) == root.path }
        guard prefs.remoteFolders != before else { return nil }
        log.info("remote: the iPhone app took a folder out of the list")
        return WebLibrary.roots(of: await folderIndex()).map(\.name)
    }

    /// Moves what Delete on the iPhone named to the Trash: songs of the folders, then files of the Synced folder, which
    /// keep their tombstones so the sync doesn't bring them back.
    nonisolated private static func trash(_ paths: [String], synced: [String], roots: [WebTrash.Root]) -> WebTrash.Result {
        let extensions = SongName.mediaExtensions.subtracting(["mid", "midi"])
        var result = WebTrash.trash(paths, in: roots, extensions: extensions)
        var seen: Set<String> = []
        for path in synced where seen.insert(path).inserted {
            guard extensions.contains((path as NSString).pathExtension.lowercased()), let url = WebSync.resolve(path) else {
                result.refused.append(path)
                continue
            }
            let exists = FileManager.default.fileExists(atPath: url.path)
            do {
                try WebSync.delete(path)
                if exists { result.synced.append(path) } else { result.missing.append(path) }
            } catch {
                result.refused.append(path)
            }
        }
        return result
    }

    @discardableResult
    private func reindex(_ folders: [String]) -> Task<FolderIndex, Never> {
        if let indexing, indexing.folders == folders { return indexing.task }
        let task = Task.detached(priority: .utility) { FolderIndex.build(folders, id: { WebRemote.id($0) }) }
        indexing = (folders, task)
        let generation = indexGeneration
        Task { @MainActor in
            let value = await task.value
            if indexing?.task == task { indexing = nil }
            guard generation == indexGeneration, folders == UserDefaults.standard.stringArray(forKey: "remoteFolders") ?? [] else { return }
            index = (folders, Date(), value)
            if value.full { log.info("remote: the folders hold over \(FolderIndex.limit) songs, the rest aren't listed") }
        }
        return task
    }

    nonisolated private static func file(_ song: Int, in index: FolderIndex) -> WebFile {
        let song = index.songs[song]
        return WebFile(id: song.id, title: song.name, folder: index.folders[song.folder].name)
    }

    /// Up to 300 songs of the folders whose name has every word of `query`, newest first.
    private func macFiles(matching query: String) async -> WebFiles {
        let folders = UserDefaults.standard.stringArray(forKey: "remoteFolders") ?? []
        let words = query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).split(separator: " ").map(String.init)
        let index = await folderIndex()
        return await Task.detached(priority: .userInitiated) {
            var files: [WebFile] = []
            for song in index.newest where words.allSatisfy(index.songs[song].search.contains) {
                if files.count == 300 { return WebFiles(folders: folders.count, files: files, more: true) }
                files.append(Self.file(song, in: index))
            }
            return WebFiles(folders: folders.count, files: files, more: false)
        }.value
    }

    /// A folder by its ID, or the top of the Files screen: the music folders of Settings > Library, or the contents of the only
    /// one, with the 10 newest songs. Songs are sorted by `name`, or by the date they were added (`added`).
    private func macFolder(id: String?, sort: String) async -> WebFolder? {
        let configured = (UserDefaults.standard.stringArray(forKey: "remoteFolders") ?? []).count
        let index = await folderIndex()
        let top = (id ?? "").isEmpty
        let folder: Int?
        if top {
            folder = index.roots.count == 1 ? index.roots[0] : nil
        } else {
            guard let id, let found = index.folderIDs[id] else { return nil }
            folder = found
        }
        return await Task.detached(priority: .userInitiated) {
            let subfolders = (folder.map { index.folders[$0].folders } ?? index.roots).filter { index.folders[$0].count > 0 }
            var songs = folder.map { index.folders[$0].songs } ?? []
            if sort == "added" { songs.sort { index.songs[$0].added > index.songs[$1].added } }
            return WebFolder(
                folders: configured, name: top ? nil : folder.map { index.folders[$0].name },
                subfolders: subfolders.map { WebFolderRow(id: index.folders[$0].id, name: index.folders[$0].name, count: index.folders[$0].count) },
                files: songs.prefix(3000).map { Self.file($0, in: index) },
                recent: top ? index.newest.prefix(10).map { Self.file($0, in: index) } : [],
                more: songs.count > 3000
            )
        }.value
    }

    /// The ID in Recents of the song whose audio is `file`: the file's own, or the link's that it was downloaded from.
    /// The phone asks for the state every second and a half, and the song that plays is the same one for minutes, so
    /// its ID is found among Recents once.
    private var playingID: (file: String, id: String)?

    private var nowCoverKept: (image: NSImage, jpeg: Data)?

    /// The cover of the song that plays, encoded once for each cover.
    func nowCoverJPEG() -> Data? {
        guard let image = nowCover() else { return nil }
        if let kept = nowCoverKept, kept.image === image { return kept.jpeg }
        guard let jpeg = SongTags.jpeg(image) else { return nil }
        nowCoverKept = (image, jpeg)
        return jpeg
    }

    func songID(file: String) async -> String {
        if let playingID, playingID.file == file { return playingID.id }
        let songs = await songs()
        let url = URL(fileURLWithPath: file)
        // A song that Recents doesn't hold yet, a moment after it started, is looked for again at the next question.
        guard let id = songs.first(where: { $0.item.file?.standardizedFileURL == url.standardizedFileURL })?.song.id else { return Self.id(url) }
        playingID = (file, id)
        return id
    }

    /// The covers as the phone gets them, since each is resized and encoded: Recents asks for twenty at once.
    private var covers: [String: Data] = [:]

    private func cover(_ id: String) async -> Data? {
        if let cover = covers[id] { return cover }
        // The rows keep small covers, so the phone's is read from the file, at its full size.
        guard let item = await item(id) else { return nil }
        var image = item.artwork
        if let file = item.file, let full = await QueueItem.cover(of: file) { image = full }
        guard let image, let jpeg = SongTags.jpeg(image) else { return nil }
        if covers.count >= 200 { covers.removeAll() }
        covers[id] = jpeg
        return jpeg
    }

    /// The audio file of a song, as Muskey Player would play it: the file, or the download of a link.
    private func file(of id: String) async -> String? {
        guard let file = await item(id)?.file, FileManager.default.fileExists(atPath: file.path) else { return nil }
        return file.path
    }

    private func run(_ action: WebAction, write: Bool) async -> WebResponse {
        if let key = action.key, Int(key) == nil || abs(Int(key) ?? 0) > 12 { return .text("Wrong key", status: 400) }
        if let stems = action.stems, !stems.allSatisfy(Self.stemNames.contains) { return .text("Wrong instruments", status: 400) }
        if let speed = action.speed, !(0.5 ... 1.5).contains(speed) { return .text("Wrong speed", status: 400) }
        if let from = action.from, let to = action.to, to <= from { return Self.json(WebJob(CLIResponse(error: "The part ends before it starts", done: true))) }
        if (action.from ?? 0) < 0 || (action.to ?? 1) <= 0 { return .text("Wrong part", status: 400) }
        if let notes = action.notes, notes != "auto", !Self.stemNames.contains(notes) || notes == "drums" { return .text("Wrong instrument", status: 400) }
        guard let item = await item(action.song) else { return Self.json(WebJob(CLIResponse(error: "That song is no longer on the Mac", done: true))) }
        var request = CLIRequest(command: write ? .write : .play, headless: WebRemote.headless)
        // A link plays from its download, which Muskey Player keeps in the cache.
        request.inputs = [item.url.isFileURL ? item.url.path : item.url.absoluteString]
        request.key = action.key
        request.stems = action.stems
        request.speed = action.speed
        request.from = action.from
        request.to = action.to
        request.notes = action.notes
        request.ownChanges = write ? nil : action.ownChanges
        if write {
            guard let format = action.format, format == "m4a" || format == "json" else { return .text("Wrong format", status: 400) }
            request.format = CLIFormat(rawValue: format)
            if format == "json" {
                // The sheet moves the notes itself, with the key that the page shows.
                request.key = nil
                request.notes = request.notes ?? "auto"
            }
        }
        return Self.json(WebJob(CLIService.shared.handle(request)))
    }
}

/// The Mac's settings that a paired phone shows and changes through `/api/settings`: only Noiseblend integration for now. A
/// change names only the settings that it changes, and the answer names every setting with its value after the change.
/// `appStore` is the App Store page of Muskey for iPhone and iPad, only while the App Store lists it, and a change of it
/// is ignored.
struct WebSettings: Codable, Equatable {
    var onlineKeys: Bool?
    var appStore: String?

    @MainActor static func current() -> WebSettings {
        WebSettings(onlineKeys: Preferences.shared.onlineKeys, appStore: AppStoreLink.current?.page.absoluteString)
    }

    /// The change in the body of a POST, or nil when the body can't be read or changes nothing that the Mac knows.
    static func change(_ body: Data) -> WebSettings? {
        guard let change = try? JSONDecoder().decode(WebSettings.self, from: body), change.onlineKeys != nil else { return nil }
        return change
    }
}

/// An instrument's volume from the phone: `stem` by its name in lowercase, `volume` from 0 to 1.5.
struct WebVolume: Decodable {
    let stem: String
    let volume: Double
}

/// A change of the region loop: `press` as R does it (start, end, then clear), `set` from `start` to `end` after a drag
/// across the waveform, `move` of the `which` end (`start` or `end`) to `seconds`, and `clear`.
struct WebLoop: Decodable {
    let action: String
    let start: Double?
    let end: Double?
    let which: String?
    let seconds: Double?
    /// How far the phone's sound is behind the Mac's when the loop button is pressed there.
    let behind: Double?

    var valid: Bool {
        let finite = { (value: Double?) in value.map { $0.isFinite && $0 >= 0 } ?? false }
        switch action {
        case "press": return behind == nil || finite(behind)
        case "clear": return true
        case "set": return finite(start) && finite(end)
        case "move": return (which == "start" || which == "end") && finite(seconds)
        default: return false
        }
    }
}

/// Record, Stop, Cancel and the changes of a recording, from the phone.
struct WebMic: Decodable {
    /// start, stop, cancel, pause, resume, sensitivity or toggle.
    let action: String
    /// For start: `mac` or `phone`.
    var source: String?
    /// For start from a phone: its rate and its name, like iPhone.
    var rate: Double?
    var device: String?
    /// For sensitivity: each from 0 to 1.
    var silence: Double?
    var noise: Double?
    var speech: Double?
    /// For toggle: the moment of the part that is added to the key or left out.
    var at: Double?
    /// The phone's token for its samples, made by the server, never sent by the page.
    var token: String?

    enum CodingKeys: CodingKey { case action, source, rate, device, silence, noise, speech, at }

    var valid: Bool {
        let unit = { (value: Double?) in value.map { $0.isFinite && (0 ... 1).contains($0) } ?? true }
        switch action {
        case "start":
            if source == "phone" { return rate.map { $0.isFinite && (8000 ... 192_000).contains($0) } ?? false }
            return source == "mac"
        case "stop", "cancel", "pause", "resume": return true
        case "sensitivity": return unit(silence) && unit(noise) && unit(speech)
        case "toggle": return at.map { $0.isFinite && $0 >= 0 } ?? false
        default: return false
        }
    }

    /// The phone's name for the HUD, at most 40 letters.
    var deviceName: String {
        let name = (device ?? "").filter { !$0.isNewline }.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "Phone" : String(name.prefix(40))
    }
}

struct WebWave: Encodable {
    let duration: Double
    let rate: Double
    /// Base64 of one byte per level.
    let levels: String
    /// One row of levels per instrument, while some instruments are off.
    let lanes: [Lane]?

    struct Lane: Encodable {
        /// The instrument, as the phone names it in lowercase.
        let name: String
        /// Base64 of one byte per level, 0 for a moment that wasn't heard yet.
        let levels: String
    }
}

/// A play, pause or move of the song that plays on the Mac: `play`, `pause`, `back`, `forward`, `seek` to `seconds`,
/// or `start`, which starts the song over as the 0 key does in karaoke.
struct WebTransport: Decodable {
    let action: String
    let seconds: Double?

    var valid: Bool {
        switch action {
        case "play", "pause", "back", "forward", "start", "next", "previous": true
        case "seek": seconds.map { $0.isFinite && $0 >= 0 } ?? false
        default: false
        }
    }
}

/// The first of two answers of `WebRemote.bounded`: the work or the timeout.
private final class BoundedOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func claim() -> Bool {
        lock.withLock {
            defer { done = true }
            return !done
        }
    }
}

/// The answer of `POST /api/tv/volume`.
private struct WebTVVolume: Encodable {
    let ok: Bool
    var level: Double?
    var error: String?
}

/// The answer of `POST /api/tv/open`, `pair`, `pin`, `cancel` and `unpair`.
struct WebTVOpen: Encodable {
    let ok: Bool
    let tv: String?
    let error: String?
}
