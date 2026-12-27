import AppKit
import Carbon.HIToolbox
import Combine
import IOKit.ps

/// A key with Carbon modifiers, the way `RegisterEventHotKey` takes it.
struct Shortcut: Codable, Equatable {
    var keyCode: Int
    var modifiers: Int
    var key: String

    static let `default` = Shortcut(keyCode: kVK_ANSI_M, modifiers: controlKey | cmdKey, key: "M")
    /// Records from the microphone: R for Record, and a key that isn't one modifier away from the hotkey ⌃⌘M.
    static let mic = Shortcut(keyCode: kVK_ANSI_R, modifiers: controlKey | optionKey | cmdKey, key: "R")
    /// Downloads the link on the clipboard into the library: D for Download. macOS leaves ⌃⌥⌘D free.
    static let link = Shortcut(keyCode: kVK_ANSI_D, modifiers: controlKey | optionKey | cmdKey, key: "D")
    /// Opens the vinyl cabinet from any app: L for Library, ⌘L over the HUD with ⌃⌥. macOS leaves ⌃⌥⌘L free.
    static let cabinet = Shortcut(keyCode: kVK_ANSI_L, modifiers: controlKey | optionKey | cmdKey, key: "L")
    /// Opens Jump to from any app: J for Jump, as in Winamp, and J over the HUD with ⌃⌥⌘. macOS leaves ⌃⌥⌘J free.
    static let jump = Shortcut(keyCode: kVK_ANSI_J, modifiers: controlKey | optionKey | cmdKey, key: "J")
    /// The defaults before the keys were named after what they do: ⌃⌥⌘M, ⌃⌥⌘L and ⌃⌥⌘B.
    static let oldDefaults: [(key: String, old: Shortcut, new: Shortcut)] = [
        ("micHotkey", Shortcut(keyCode: kVK_ANSI_M, modifiers: controlKey | optionKey | cmdKey, key: "M"), .mic),
        ("linkHotkey", Shortcut(keyCode: kVK_ANSI_L, modifiers: controlKey | optionKey | cmdKey, key: "L"), .link),
        ("cabinetHotkey", Shortcut(keyCode: kVK_ANSI_B, modifiers: controlKey | optionKey | cmdKey, key: "B"), .cabinet),
    ]

    init(keyCode: Int, modifiers: Int, key: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.key = key
    }

    /// Q, W, C, V, X, Z, A, S, H, M, N, T, O, P, F, comma, Tab, Space and `.
    private static let appKeys: Set<Int> = [
        kVK_ANSI_Q, kVK_ANSI_W, kVK_ANSI_C, kVK_ANSI_V, kVK_ANSI_X, kVK_ANSI_Z, kVK_ANSI_A, kVK_ANSI_S, kVK_ANSI_H, kVK_ANSI_M, kVK_ANSI_N,
        kVK_ANSI_T, kVK_ANSI_O, kVK_ANSI_P, kVK_ANSI_F, kVK_ANSI_Comma, kVK_Tab, kVK_Space, kVK_ANSI_Grave,
    ]

    /// Nil for a key without ⌘, ⌃ or ⌥, which would take a key that other apps need for typing.
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard !flags.isDisjoint(with: [.command, .control, .option]) else { return nil }
        // ⌘ with one of the keys that every app uses, like ⌘W pressed to close Settings, would take that key from
        // all of them.
        if flags.subtracting(.shift) == .command, Self.appKeys.contains(Int(event.keyCode)) { return nil }
        var modifiers = 0
        if flags.contains(.command) { modifiers |= cmdKey }
        if flags.contains(.control) { modifiers |= controlKey }
        if flags.contains(.option) { modifiers |= optionKey }
        if flags.contains(.shift) { modifiers |= shiftKey }
        let code = Int(event.keyCode)
        self.init(keyCode: code, modifiers: modifiers, key: Self.names[code] ?? event.charactersIgnoringModifiers?.uppercased() ?? "?")
    }

    var symbols: String {
        (modifiers & controlKey != 0 ? "⌃" : "") + (modifiers & optionKey != 0 ? "⌥" : "")
            + (modifiers & shiftKey != 0 ? "⇧" : "") + (modifiers & cmdKey != 0 ? "⌘" : "") + key
    }

    var keyEquivalent: (key: String, modifiers: NSEvent.ModifierFlags) {
        var flags: NSEvent.ModifierFlags = []
        if modifiers & cmdKey != 0 { flags.insert(.command) }
        if modifiers & controlKey != 0 { flags.insert(.control) }
        if modifiers & optionKey != 0 { flags.insert(.option) }
        if modifiers & shiftKey != 0 { flags.insert(.shift) }
        return (key.count == 1 ? key.lowercased() : "", flags)
    }

    private static let names: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7",
        kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
    ]
}

enum MenuBarIcon: String, CaseIterable {
    case always, pitchChange
}

/// How fast the record turns in the HUD and the mini player, in turns a minute like a turntable's speeds. Karaoke's
/// calmer record keeps the same ratio to it.
enum RecordSpeed: Double, CaseIterable {
    case still = 0
    case crawl = 2
    case slowest = 4
    case slower = 8.333
    case slow = 16.667
    case standard = 33.333
    case fast = 45
    case fastest = 78

    var title: String {
        switch self {
        case .still: "Still"
        case .crawl: "2 rpm"
        case .slowest: "4 rpm"
        case .slower: "8⅓ rpm"
        case .slow: "16⅔ rpm"
        case .standard: "33⅓ rpm"
        case .fast: "45 rpm"
        case .fastest: "78 rpm"
        }
    }

    /// The speed against 33⅓ turns a minute, which the record's turn is drawn at.
    var rate: Double { rawValue / RecordSpeed.standard.rawValue }
}

/// How long cached stems and songs downloaded from links are kept after they were last played.
enum CacheCleanup: TimeInterval, CaseIterable {
    case every10Minutes = 600
    case hourly = 3600
    case every12Hours = 43200
    case daily = 86400
    case every3Days = 259_200
    case weekly = 604_800
    case monthly = 2_592_000
    case never = 0

    var title: String {
        switch self {
        case .every10Minutes: "10 minutes"
        case .hourly: "1 hour"
        case .every12Hours: "12 hours"
        case .daily: "1 day"
        case .every3Days: "3 days"
        case .weekly: "1 week"
        case .monthly: "1 month"
        case .never: "Never"
        }
    }
}

/// What listens to the song to time its lyrics, and to write lyrics that LRCLIB doesn't have.
/// How the song steps back in itself when the separated stems take over, or the lyrics delay starts.
enum RewindEffect: String, CaseIterable {
    /// A backspin, like a record pulled back by hand.
    case scratch
    /// A fade out of what plays, then a fade in of the earlier moment.
    case fade
}

/// When the lyrics timing is checked and fitted without a click (Settings > Lyrics > Timing detection conditions).
/// A click on the Fix timing pill checks in every case.
enum TimingConditions: String, CaseIterable {
    case always
    /// Not while Low Power Mode is on, which asks apps to hold back on work that can wait.
    case notLowPower
    /// Only while the Mac runs on its power adapter.
    case onAdapter

    /// The conditions hold at this moment.
    var hold: Bool {
        switch self {
        case .always: true
        case .notLowPower: !ProcessInfo.processInfo.isLowPowerModeEnabled
        case .onAdapter: Self.runsOnAdapter
        }
    }

    private static var runsOnAdapter: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return true }
        return IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? != kIOPMBatteryPowerKey
    }
}

enum LyricsTranscription: String, CaseIterable {
    /// Apple's speech model on the Mac. It only times lyrics, and writes none.
    case apple
    /// A Whisper server with the OpenAI transcription API, like whisper.cpp's server or a dictation app's.
    case server
    /// Whisper Turbo on the Mac, from a model downloaded in Settings.
    case model
}

/// What the hotkey opens, and a double press opens the other one.
enum HotkeyAction: String, CaseIterable {
    /// A listen to the song that plays.
    case listen
    /// The HUD with Live system sound, Open File, Open URL, Microphone and the recents, without a listen.
    case sources

    var title: String {
        switch self {
        case .listen: "Listen to system sound"
        case .sources: "Show sources"
        }
    }

    /// What a double press of the hotkey does, under the item in the menu of Settings > General > Hotkey.
    var doublePress: String {
        switch self {
        case .listen: "Double press to show sources"
        case .sources: "Double press to listen to system sound"
        }
    }

    var other: HotkeyAction { self == .listen ? .sources : .listen }
}

/// Settings that Muskey reads as it runs. Each change is saved right away.
final class Preferences: ObservableObject {
    static let shared = Preferences()
    static let listenLengths = [10, 15, 20, 30]

    private let defaults = UserDefaults.standard

    /// Each hotkey is nil once it was removed in Settings, which is saved apart from one that was never set, so the
    /// default doesn't come back at the next launch.
    @Published var hotkey: Shortcut? {
        didSet {
            Self.save(hotkey, "hotkey")
            release(hotkey, keeping: \.hotkey)
        }
    }
    /// What a press of the hotkey opens: a listen to the system sound, or the HUD with the sources and no listen, for
    /// people who mostly open files and links. A double press opens the other one (the menu beside the hotkey in Settings > General).
    @Published var hotkeyAction: HotkeyAction {
        didSet { defaults.set(hotkeyAction.rawValue, forKey: "hotkeyAction") }
    }
    /// Records from the microphone, and stops the recording (Settings > General > Microphone hotkey).
    @Published var micHotkey: Shortcut? {
        didSet {
            Self.save(micHotkey, "micHotkey")
            release(micHotkey, keeping: \.micHotkey)
        }
    }
    @Published var micHotkeyFailed = false
    /// Downloads the link on the clipboard into the library, a song or a whole album (Settings > General > Download
    /// music from copied URL).
    @Published var linkHotkey: Shortcut? {
        didSet {
            Self.save(linkHotkey, "linkHotkey")
            release(linkHotkey, keeping: \.linkHotkey)
        }
    }
    @Published var linkHotkeyFailed = false
    @Published var recordingLinkHotkey = false
    /// Opens the vinyl cabinet in the HUD from any app, and closes it (Settings > General > Vinyl cabinet hotkey).
    @Published var cabinetHotkey: Shortcut? {
        didSet {
            Self.save(cabinetHotkey, "cabinetHotkey")
            release(cabinetHotkey, keeping: \.cabinetHotkey)
        }
    }
    @Published var cabinetHotkeyFailed = false
    @Published var recordingCabinetHotkey = false
    /// Opens Jump to from any app, the search over the library's songs, albums and artists (Settings > General > Jump
    /// to hotkey).
    @Published var jumpHotkey: Shortcut? {
        didSet {
            Self.save(jumpHotkey, "jumpHotkey")
            release(jumpHotkey, keeping: \.jumpHotkey)
        }
    }
    @Published var jumpHotkeyFailed = false
    @Published var recordingJumpHotkey = false
    /// The microphone that records, by its unique ID, empty for the one that macOS uses (Settings > Listening >
    /// Microphone). Its name is kept for the message when it isn't there.
    @Published var micDevice: String {
        didSet { defaults.set(micDevice, forKey: "micDevice") }
    }
    @Published var micDeviceName: String {
        didSet { defaults.set(micDeviceName, forKey: "micDeviceName") }
    }
    @Published var recordingMicHotkey = false
    /// The sensitivity of the last recording from the microphone, which the next one starts with.
    @Published var micSensitivity: RecordingSensitivity {
        didSet { defaults.set(try? JSONEncoder().encode(micSensitivity), forKey: "micSensitivity") }
    }
    /// The hotkey is taken by another app.
    @Published var hotkeyFailed = false
    /// The recorder in Settings waits for a shortcut, so the hotkey is off until it gets one.
    @Published var recordingHotkey = false
    @Published var launchAtLogin: Bool {
        didSet { defaults.set(launchAtLogin, forKey: "launchAtLogin") }
    }
    @Published var menuBarIcon: MenuBarIcon {
        didSet { defaults.set(menuBarIcon.rawValue, forKey: "menuBarIcon") }
    }
    @Published var listenSeconds: Int {
        didSet { defaults.set(listenSeconds, forKey: "listenSeconds") }
    }
    @Published var rememberKeys: Bool {
        didSet { defaults.set(rememberKeys, forKey: "rememberKeys") }
    }
    /// Asks noiseblend.com for the key of a song that a listen starts on, by its title, artist, album and length. Off
    /// by default, so that a new install finds keys only on the Mac until Noiseblend integration is turned on.
    @Published var onlineKeys: Bool {
        didSet { defaults.set(onlineKeys, forKey: "onlineKeys") }
    }
    /// Listens to each song that starts playing with no key known, without the HUD, for the key in the menu bar.
    @Published var alwaysListen: Bool {
        didSet { defaults.set(alwaysListen, forKey: "alwaysListen") }
    }
    /// A two-finger swipe to the left plays the next song, the way content follows the fingers with natural scrolling.
    /// Off by default: a swipe to the right plays the next song.
    @Published var naturalSwipes: Bool {
        didSet { defaults.set(naturalSwipes, forKey: "naturalSwipes") }
    }
    /// The second row of keys in the wide layout and the inner ring of the card, with the keys in the other mode.
    @Published var relativeKeys: Bool {
        didSet { defaults.set(relativeKeys, forKey: "relativeKeys") }
    }
    @Published var lyricsTranscription: LyricsTranscription {
        didSet { defaults.set(lyricsTranscription.rawValue, forKey: "lyricsTranscription") }
    }
    /// Karaoke mutes the vocals, and plays them again once it closes.
    @Published var karaokeMutesVocals: Bool {
        didSet { defaults.set(karaokeMutesVocals, forKey: "karaokeMutesVocals") }
    }
    /// Karaoke starts the song over from its beginning, which plays with the vocals while they are separated, and
    /// rewinds to the beginning once they are. Without it, karaoke rewinds only to the moment it opened.
    @Published var karaokeRestarts: Bool {
        didSet { defaults.set(karaokeRestarts, forKey: "karaokeRestarts") }
    }
    /// How the song steps back in itself (Settings > Instruments and vocals > Rewind effect).
    @Published var rewindEffect: RewindEffect {
        didSet { defaults.set(rewindEffect.rawValue, forKey: "rewindEffect") }
    }
    /// Lyrics with times of a song from another app are checked against its vocals, and lyrics without times are
    /// fitted onto them (Settings > Lyrics > Timing).
    @Published var lyricsLiveTiming: Bool {
        didSet { defaults.set(lyricsLiveTiming, forKey: "lyricsLiveTiming") }
    }
    @Published var timingConditions: TimingConditions {
        didSet { defaults.set(timingConditions.rawValue, forKey: "timingConditions") }
    }
    /// The chords over the lyrics of a song in Muskey Player, shown or hidden with the Chords pill in the row of the
    /// lyrics' service, and kept for the next songs.
    @Published var lyricsChords: Bool {
        didSet { defaults.set(lyricsChords, forKey: "lyricsChords") }
    }
    /// Karaoke blurs and dims the rest of the screen around the glass.
    @Published var karaokeBackdrop: Bool {
        didSet { defaults.set(karaokeBackdrop, forKey: "karaokeBackdrop") }
    }
    /// The format that Save Song writes, kept from the last save.
    @Published var saveFormat: SaveFormat {
        didSet { defaults.set(saveFormat.rawValue, forKey: "saveFormat") }
    }
    /// The bit rate of the last MP3 or AAC that Save Song wrote, in kbit/s, 0 before one was written.
    @Published var saveBitRate: Int {
        didSet { defaults.set(saveBitRate, forKey: "saveBitRate") }
    }
    /// The format and the bit rate that Save Song picks first.
    var saveChoice: SaveChoice {
        get { SaveChoice(format: saveFormat, kbps: saveBitRate > 0 ? saveBitRate : nil) }
        set {
            saveFormat = newValue.format
            if let kbps = newValue.kbps { saveBitRate = kbps }
        }
    }
    /// The pitch change, the tempo change and the stems stop once the song has been paused for `pauseStopSeconds` with
    /// the HUD hidden (Settings > General > Pause timeout).
    @Published var pauseStop: Bool {
        didSet { defaults.set(pauseStop, forKey: "pauseStop") }
    }
    @Published var pauseStopSeconds: Int {
        didSet { defaults.set(pauseStopSeconds, forKey: "pauseStopSeconds") }
    }
    /// The HUD closes `autoHideSeconds` after it shows a key (Settings > HUD > Auto-hide). Off, a HUD that a person
    /// opened stays up until it is closed.
    @Published var autoHide: Bool {
        didSet { defaults.set(autoHide, forKey: "autoHide") }
    }
    @Published var autoHideSeconds: Int {
        didSet { defaults.set(autoHideSeconds, forKey: "autoHideSeconds") }
    }
    /// Cached stems and downloaded songs that weren't played for this long are deleted (Settings > General > Cache).
    @Published var cacheCleanup: CacheCleanup {
        didSet { defaults.set(cacheCleanup.rawValue, forKey: "cacheCleanup") }
    }
    @Published var recordSpeed: RecordSpeed {
        didSet { defaults.set(recordSpeed.rawValue, forKey: "recordSpeed") }
    }
    /// The base URL of the Whisper server, up to `/v1`.
    @Published var whisperServer: String {
        didSet { defaults.set(whisperServer, forKey: "whisperServer") }
    }
    /// The waveform of the whole song in the HUD (Settings > HUD > Waveform, and W over the HUD).
    @Published var waveform: Bool {
        didSet { defaults.set(waveform, forKey: "waveform") }
    }
    @Published var waveformStyle: WaveformStyle {
        didSet { defaults.set(waveformStyle.rawValue, forKey: "waveformStyle") }
    }
    /// The stems that get a lane in the waveform (⌥W), from the chips under the lanes.
    @Published var waveformLanes: Set<Stem> {
        didSet { defaults.set(waveformLanes.map(\.rawValue).sorted(), forKey: "waveformLanes") }
    }
    /// The floating mini player (M over the HUD, Settings > Mini player).
    @Published var miniPlayer: Bool {
        didSet { defaults.set(miniPlayer, forKey: "miniPlayer") }
    }
    @Published var miniLayout: MiniLayout {
        didSet { defaults.set(try? JSONEncoder().encode(miniLayout), forKey: "miniLayout") }
    }
    /// The background behind the mini player's record and song (Settings > Mini player > Background).
    @Published var miniBackground: MiniBackground {
        didSet { defaults.set(try? JSONEncoder().encode(miniBackground), forKey: "miniBackground") }
    }
    /// Whether the song goes beside the record, above or below it, on the record itself, or where the screen has room
    /// (Settings > Mini player > Layout).
    @Published var miniDirection: MiniDirection {
        didSet { defaults.set(miniDirection.rawValue, forKey: "miniDirection") }
    }
    /// The modifier that, tapped with the pointer over the mini player, fades it and lets clicks through it until the
    /// pointer leaves it (Settings > Mini player > Fade key).
    @Published var miniFadeKey: FadeKey {
        didSet { defaults.set(miniFadeKey.rawValue, forKey: "miniFadeKey") }
    }
    /// A three-finger tap on the trackpad fades the mini player under the pointer and brings it back (Settings > Mini
    /// player > Fade).
    @Published var miniThreeFingerTap: Bool {
        didSet { defaults.set(miniThreeFingerTap, forKey: "miniThreeFingerTap") }
    }
    /// The size of the mini player's record against its usual size (Settings > Mini player > Record > Size).
    @Published var miniRecordScale: Double {
        didSet { defaults.set(miniRecordScale, forKey: "miniRecordScale") }
    }
    /// Settings > Remote > Web remote: the page that paired devices open to play and change songs of Recents.
    @Published var webRemote: Bool {
        didSet {
            defaults.set(webRemote, forKey: "webRemote")
            Task { @MainActor in WebRemote.shared.update() }
        }
    }
    /// Settings > Remote > Address: the host that the pairing link and the links of `muskey --link` carry, as it goes
    /// in a URL. Nil picks Tailscale, then the local network (`WebAddresses.linkHost`).
    @Published var remoteAddress: String? {
        didSet {
            if let remoteAddress {
                defaults.set(remoteAddress, forKey: WebAddresses.choiceKey)
            } else {
                defaults.removeObject(forKey: WebAddresses.choiceKey)
            }
        }
    }
    /// Settings > Remote > Hide HUD for phone actions: requests from the web remote run with the HUD hidden
    /// (`WebRemote.headless`, which reads the key itself off the main thread).
    @Published var remoteHeadless: Bool {
        didSet { defaults.set(remoteHeadless, forKey: "remoteHeadless") }
    }
    /// Settings > Remote > HTTPS on Tailscale: the Tailscale addresses serve the remote and the links over HTTPS, with
    /// Tailscale's certificate for the Mac's MagicDNS name. Off by default, since getting the certificate
    /// puts that name in Let's Encrypt's public logs.
    @Published var remoteHTTPS: Bool {
        didSet {
            defaults.set(remoteHTTPS, forKey: WebLinks.httpsKey)
            Task { @MainActor in WebLinks.shared.httpsChanged() }
        }
    }
    /// Settings > Library > Music folders: the folders whose songs the vinyl cabinet, the web remote and the iPhone app
    /// list, by path. The key keeps its old name, which the iPhone sync and the remote read.
    @Published var remoteFolders: [String] {
        didSet { defaults.set(remoteFolders, forKey: "remoteFolders") }
    }
    /// Settings > Library > Add downloads to Apple Music: downloads that arrive in the Music folders are handed to the Music app
    /// through its Automatically Add folder (`MusicAutoAdd`). Off by default.
    @Published var addToMusic: Bool {
        didSet { defaults.set(addToMusic, forKey: "addToMusic") }
    }
    /// Settings > Library > Play downloaded songs: a song of the link hotkey plays as soon as it downloads, with its tags on
    /// the back of the record. Off, it only waits in Downloads. On by default.
    /// Settings > Library > Save analysis in tags: Analyze writes the key, the tempo and ReplayGain into the tags of the
    /// songs of the music folders that lack them (`WebLibrary.savesAnalysis` reads it off the main thread). On by default.
    @Published var saveAnalysisTags: Bool {
        didSet { defaults.set(saveAnalysisTags, forKey: "saveAnalysisTags") }
    }

    /// Settings > Library > Analyze new songs: songs that come to the music folders are measured without asking, once the
    /// song analysis model is installed (`LibraryAnalyzer`). On by default.
    @Published var analyzeNewSongs: Bool {
        didSet {
            defaults.set(analyzeNewSongs, forKey: "analyzeNewSongs")
            let on = analyzeNewSongs
            Task { @MainActor in LibraryAnalyzer.shared.settingChanged(on) }
        }
    }
    /// Settings > Library > Loudness normalization: Muskey Player plays every song at most as loud as a common level,
    /// from its ReplayGain tags or a measure of the file. On by default.
    @Published var loudnessNormalization: Bool {
        didSet { defaults.set(loudnessNormalization, forKey: "loudnessNormalization") }
    }
    /// Settings > Library > Fade between songs: a song that is changed while it plays in Muskey Player fades out, and the
    /// next one fades in. On by default.
    @Published var songFade: Bool {
        didSet { defaults.set(songFade, forKey: "songFade") }
    }
    /// Settings > Library > Fade on pause: Muskey Player fades out at a pause and back in at the play after it. On by default.
    @Published var pauseFade: Bool {
        didSet { defaults.set(pauseFade, forKey: "pauseFade") }
    }
    @Published var playDownloads: Bool {
        didSet { defaults.set(playDownloads, forKey: "playDownloads") }
    }
    /// Settings > General > Notices > Playlist downloads: the pill shows the songs that a sync of a playlist album
    /// downloads, also after the check every 30 minutes. On by default.
    @Published var playlistNotice: Bool {
        didSet { defaults.set(playlistNotice, forKey: "playlistNotice") }
    }
    /// Settings > Library > Download folder: where the link hotkey adds songs and albums, by path. Nil for Automatic, the
    /// Synced folder or else the first music folder, which is also used while the picked folder can't be reached.
    @Published var downloadFolder: String? {
        didSet { defaults.set(downloadFolder, forKey: "downloadFolder") }
    }
    /// Settings > Library > Worn sleeves: the vinyl cabinet draws the worn styles of each album's sleeve on its cover,
    /// as the iPhone does. On by default.
    @Published var wornSleeves: Bool {
        didSet { defaults.set(wornSleeves, forKey: "wornSleeves") }
    }
    /// Settings > Library > Music folders, the folder with Two-way sync: the one music folder that the iPhone and iPad
    /// app syncs with its Muskey folder, by path. Always one of `remoteFolders`.
    @Published var remoteSyncFolder: String? {
        didSet {
            if let remoteSyncFolder {
                defaults.set(remoteSyncFolder, forKey: WebSync.folderKey)
            } else {
                defaults.removeObject(forKey: WebSync.folderKey)
            }
            WebSync.folderChanged()
        }
    }
    /// Moves the Two-way sync to `path`, or turns it off for nil: the Two-way sync button in Settings > Library, and the
    /// folder picked in the iPhone app's Settings. A folder that isn't a music folder yet joins the list, as Add Folder
    /// adds it, since the synced folder is always one of them. A folder of the list named through a link is found by
    /// its real path and keeps the name that the list gives it.
    func setSyncFolder(_ path: String?) {
        guard let path else { return remoteSyncFolder = nil }
        if let listed = remoteFolders.first(where: { realPath($0) == realPath(path) }) {
            remoteSyncFolder = listed
        } else {
            remoteFolders.append(path)
            remoteSyncFolder = path
        }
    }

    /// Settings > General > Send error reports. The key is the one that the other Low Tech Guys apps use.
    @Published var errorReports: Bool {
        didSet { defaults.set(errorReports, forKey: "enableSentry") }
    }

    /// Two hotkeys can't share a shortcut, because macOS gives it to only one of them. The hotkey that held the
    /// shortcut before is removed, which is how two of them are swapped in Settings.
    private func release(_ shortcut: Shortcut?, keeping kept: ReferenceWritableKeyPath<Preferences, Shortcut?>) {
        guard let shortcut else { return }
        for key in [\Preferences.hotkey, \.micHotkey, \.linkHotkey, \.cabinetHotkey, \.jumpHotkey] where key != kept {
            if let held = self[keyPath: key], held.keyCode == shortcut.keyCode, held.modifiers == shortcut.modifiers {
                self[keyPath: key] = nil
            }
        }
    }

    /// A removed hotkey is saved as JSON null.
    private static func save(_ shortcut: Shortcut?, _ key: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(shortcut), forKey: key)
    }

    /// The default for a hotkey that was never set or can't be read, and nil for one that was removed.
    private static func load(_ key: String, _ standard: Shortcut) -> Shortcut? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return standard }
        do { return try JSONDecoder().decode(Shortcut?.self, from: data) } catch { return standard }
    }

    /// A hotkey that was saved with its old default takes the new default, once. A hotkey that someone picked stays.
    private static func moveOldDefaults() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "hotkeysRenamed") else { return }
        defaults.set(true, forKey: "hotkeysRenamed")
        for (key, old, new) in Shortcut.oldDefaults {
            guard let data = defaults.data(forKey: key), let saved = try? JSONDecoder().decode(Shortcut?.self, from: data),
                  saved.keyCode == old.keyCode, saved.modifiers == old.modifiers else { continue }
            save(new, key)
        }
    }

    private init() {
        Self.moveOldDefaults()
        defaults.register(defaults: ["launchAtLogin": true, "rememberKeys": true, "onlineKeys": false, "relativeKeys": false, "listenSeconds": 20, "karaokeMutesVocals": true, "karaokeRestarts": true, "karaokeBackdrop": true, "lyricsChords": true, "lyricsLiveTiming": true, "pauseStop": true, "pauseStopSeconds": 10, "autoHide": false, "autoHideSeconds": 6, "cacheCleanup": CacheCleanup.weekly.rawValue, "waveform": true, "enableSentry": true])
        hotkey = Self.load("hotkey", .default)
        hotkeyAction = defaults.string(forKey: "hotkeyAction").flatMap(HotkeyAction.init) ?? .listen
        micHotkey = Self.load("micHotkey", .mic)
        linkHotkey = Self.load("linkHotkey", .link)
        cabinetHotkey = Self.load("cabinetHotkey", .cabinet)
        jumpHotkey = Self.load("jumpHotkey", .jump)
        micDevice = defaults.string(forKey: "micDevice") ?? ""
        micDeviceName = defaults.string(forKey: "micDeviceName") ?? ""
        micSensitivity = defaults.data(forKey: "micSensitivity").flatMap { try? JSONDecoder().decode(RecordingSensitivity.self, from: $0) } ?? RecordingSensitivity()
        launchAtLogin = defaults.bool(forKey: "launchAtLogin")
        menuBarIcon = defaults.string(forKey: "menuBarIcon").flatMap(MenuBarIcon.init) ?? .always
        let seconds = defaults.integer(forKey: "listenSeconds")
        listenSeconds = Self.listenLengths.contains(seconds) ? seconds : 20
        rememberKeys = defaults.bool(forKey: "rememberKeys")
        onlineKeys = defaults.bool(forKey: "onlineKeys")
        alwaysListen = defaults.bool(forKey: "alwaysListen")
        relativeKeys = defaults.bool(forKey: "relativeKeys")
        naturalSwipes = defaults.bool(forKey: "naturalSwipes")
        lyricsTranscription = defaults.string(forKey: "lyricsTranscription").flatMap(LyricsTranscription.init) ?? .apple
        whisperServer = defaults.string(forKey: "whisperServer") ?? ""
        karaokeMutesVocals = defaults.bool(forKey: "karaokeMutesVocals")
        karaokeRestarts = defaults.bool(forKey: "karaokeRestarts")
        rewindEffect = defaults.string(forKey: "rewindEffect").flatMap(RewindEffect.init) ?? .scratch
        karaokeBackdrop = defaults.bool(forKey: "karaokeBackdrop")
        lyricsChords = defaults.bool(forKey: "lyricsChords")
        lyricsLiveTiming = defaults.bool(forKey: "lyricsLiveTiming")
        timingConditions = defaults.string(forKey: "timingConditions").flatMap(TimingConditions.init) ?? .notLowPower
        pauseStop = defaults.bool(forKey: "pauseStop")
        pauseStopSeconds = min(max(defaults.integer(forKey: "pauseStopSeconds"), 1), 3600)
        autoHide = defaults.bool(forKey: "autoHide")
        autoHideSeconds = min(max(defaults.integer(forKey: "autoHideSeconds"), 1), 3600)
        cacheCleanup = CacheCleanup(rawValue: defaults.double(forKey: "cacheCleanup")) ?? .weekly
        recordSpeed = defaults.object(forKey: "recordSpeed") == nil ? .slow : RecordSpeed(rawValue: defaults.double(forKey: "recordSpeed")) ?? .slow
        waveform = defaults.bool(forKey: "waveform")
        waveformStyle = defaults.string(forKey: "waveformStyle").flatMap(WaveformStyle.init) ?? .ribbon
        waveformLanes = (defaults.array(forKey: "waveformLanes") as? [Int]).map { Set($0.compactMap(Stem.init)) } ?? [.vocals, .guitar]
        miniPlayer = defaults.bool(forKey: "miniPlayer")
        miniLayout = defaults.data(forKey: "miniLayout").flatMap { try? JSONDecoder().decode(MiniLayout.self, from: $0) } ?? MiniLayout()
        miniBackground = defaults.data(forKey: "miniBackground").flatMap { try? JSONDecoder().decode(MiniBackground.self, from: $0) } ?? MiniBackground()
        miniDirection = defaults.string(forKey: "miniDirection").flatMap(MiniDirection.init) ?? .automatic
        miniFadeKey = defaults.string(forKey: "miniFadeKey").flatMap(FadeKey.init) ?? .fn
        miniThreeFingerTap = defaults.object(forKey: "miniThreeFingerTap") as? Bool ?? true
        // The song on the record was a switch of its own before it became a layout.
        if defaults.bool(forKey: "miniSongOnRecord") {
            miniDirection = .onRecord
            defaults.set(MiniDirection.onRecord.rawValue, forKey: "miniDirection")
        }
        defaults.removeObject(forKey: "miniSongOnRecord")
        let scales = MiniPlayerView.scales
        miniRecordScale = (defaults.object(forKey: "miniRecordScale") as? Double).map { min(max($0, scales.lowerBound), scales.upperBound) } ?? 1
        errorReports = defaults.bool(forKey: "enableSentry")
        webRemote = defaults.bool(forKey: "webRemote")
        remoteAddress = defaults.string(forKey: WebAddresses.choiceKey)
        remoteHTTPS = defaults.bool(forKey: WebLinks.httpsKey)
        var folders = defaults.stringArray(forKey: "remoteFolders") ?? []
        // The Synced folder had a section of its own until it became a mark in the list of music folders, so a synced
        // folder that wasn't a music folder joins the list once. Observers don't run in an initializer, hence the write.
        if let synced = defaults.string(forKey: WebSync.folderKey),
           !folders.contains(where: { ($0 as NSString).standardizingPath == (synced as NSString).standardizingPath }) {
            folders.append(synced)
            defaults.set(folders, forKey: "remoteFolders")
        }
        remoteFolders = folders
        addToMusic = defaults.bool(forKey: "addToMusic")
        playDownloads = defaults.object(forKey: "playDownloads") as? Bool ?? true
        saveAnalysisTags = defaults.object(forKey: "saveAnalysisTags") as? Bool ?? true
        analyzeNewSongs = defaults.object(forKey: "analyzeNewSongs") as? Bool ?? true
        loudnessNormalization = defaults.object(forKey: "loudnessNormalization") as? Bool ?? true
        songFade = defaults.object(forKey: "songFade") as? Bool ?? true
        pauseFade = defaults.object(forKey: "pauseFade") as? Bool ?? true
        playlistNotice = defaults.object(forKey: "playlistNotice") as? Bool ?? true
        downloadFolder = defaults.string(forKey: "downloadFolder")
        wornSleeves = defaults.object(forKey: "wornSleeves") as? Bool ?? true
        remoteSyncFolder = defaults.string(forKey: WebSync.folderKey)
        remoteHeadless = defaults.bool(forKey: "remoteHeadless")
        saveFormat = defaults.string(forKey: "saveFormat").flatMap { SaveFormat(rawValue: $0) }.flatMap { SaveFormat.available.contains($0) ? $0 : nil } ?? .m4a
        saveBitRate = defaults.integer(forKey: "saveBitRate")
    }
}

/// A modifier that is tapped on its own, by itself and quickly: the fn key, or one side of Command, Option or Control.
enum FadeKey: String, CaseIterable {
    case fn, leftCommand, rightCommand, leftOption, rightOption, leftControl, rightControl, off

    var title: String {
        switch self {
        case .fn: "fn"
        case .leftCommand: "⌘ Left Command"
        case .rightCommand: "⌘ Right Command"
        case .leftOption: "⌥ Left Option"
        case .rightOption: "⌥ Right Option"
        case .leftControl: "⌃ Left Control"
        case .rightControl: "⌃ Right Control"
        case .off: "Off"
        }
    }

    /// The bits of the session's modifier flags for this key alone, with the side that the device sets.
    private var mask: UInt64 {
        switch self {
        case .fn: CGEventFlags.maskSecondaryFn.rawValue
        case .leftCommand: 0x08
        case .rightCommand: 0x10
        case .leftOption: 0x20
        case .rightOption: 0x40
        case .leftControl: 0x01
        case .rightControl: 0x2000
        case .off: 0
        }
    }

    /// Every modifier, so that a tap counts only when nothing else is held with it.
    private static let all: UInt64 = CGEventFlags.maskSecondaryFn.rawValue | CGEventFlags.maskCommand.rawValue | CGEventFlags.maskAlternate.rawValue
        | CGEventFlags.maskControl.rawValue | CGEventFlags.maskShift.rawValue

    /// This key is down and no other modifier is.
    func isAlone(_ flags: CGEventFlags) -> Bool {
        guard self != .off, flags.rawValue & mask != 0 else { return false }
        let group: UInt64 = switch self {
        case .fn: CGEventFlags.maskSecondaryFn.rawValue
        case .leftCommand, .rightCommand: CGEventFlags.maskCommand.rawValue
        case .leftOption, .rightOption: CGEventFlags.maskAlternate.rawValue
        case .leftControl, .rightControl: CGEventFlags.maskControl.rawValue
        case .off: 0
        }
        return flags.rawValue & Self.all & ~group == 0
    }

    /// No modifier is down.
    static func none(_ flags: CGEventFlags) -> Bool { flags.rawValue & all == 0 }
}
