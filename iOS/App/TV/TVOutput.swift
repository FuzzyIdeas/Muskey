import Foundation
import Network
import Observation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "TVOutput")

/// The Apple TVs that the Mac lists as paired, and the connection to Muskey on the one that plays the songs while the
/// Output menu has it picked. No public API on the iPhone opens an app on a TV, so the Mac opens Muskey there through
/// the Companion protocol (`POST /api/tv/open`). The iPhone finds Muskey's Bonjour service on the TV, hands it the Mac
/// and the song (TVHandoff), and then sends play, pause and seek, while the TV reports where the song is.
@MainActor @Observable
final class TVOutput {
    struct TV: Identifiable, Equatable, Decodable, Sendable {
        let id: String
        let name: String
        let model: String?
        let paired: Bool
        let found: Bool
        /// The speaker that the Mac has the TV play Muskey's music on, or nil for the one that is set on the TV.
        var speaker: Speaker?
        /// The reason that the TV didn't switch to it the last time.
        var speakerError: String?
    }

    /// A speaker on the network that a TV can play on.
    struct Speaker: Identifiable, Equatable, Decodable, Sendable {
        let id: String
        let name: String
    }

    /// The pairing that runs on the Mac: the Mac connects to the TV, the TV shows its PIN, the Mac sends the PIN, or
    /// the pairing failed with a reason that the row shows.
    struct Pairing: Equatable, Sendable {
        enum Phase: String, Sendable {
            case connecting, pin, finishing, failed
        }

        let tv: String
        var phase: Phase
        var error: String?
    }

    /// A failed Unpair, whose reason shows under the TV's row while Unpair stays there to try again.
    struct Notice: Equatable, Sendable {
        let tv: String
        let text: String
    }

    private struct Listing: Decodable {
        struct WirePairing: Decodable {
            let tv: String
            let phase: String
            let error: String?
        }

        let tvs: [TV]
        /// Nil from a Mac that pairs only in its own Settings.
        let pairing: WirePairing?
        /// Nil from a Mac that can't pick a TV's speaker.
        let speakers: [Speaker]?
    }

    /// The answer of `POST /api/tv/open`, `pair`, `pin`, `cancel` and `unpair`.
    private struct Opened: Decodable {
        let ok: Bool
        let error: String?
    }

    enum Failure: LocalizedError, Equatable {
        /// Muskey on the TV didn't show up on the network in time.
        case notFound(String)
        /// The connection ended while the song plays on the TV.
        case unreachable(String)
        /// The song isn't in the folders of a Mac, which the TV plays from.
        case notOnMac(String)
        case macUnreachable(tv: String, mac: String)
        case unplayable(String)

        var errorDescription: String? {
            switch self {
            case let .notFound(tv): String(localized: "\(tv) not found")
            case let .unreachable(tv): String(localized: "\(tv) not reachable")
            case let .notOnMac(mac): String(localized: "Not on \(mac)")
            case let .macUnreachable(tv, mac): String(localized: "\(tv) can't reach \(mac)")
            case let .unplayable(tv): String(localized: "\(tv) couldn't play the song")
            }
        }
    }

    /// The reason on the Vocals button when the TV's Mac didn't separate the instruments.
    static var stemsFailure: String { String(localized: "Couldn't separate instruments") }

    /// Muskey on the TV gets this long to show up on the network after the Mac opens it.
    static let findSeconds = 12.0

    /// The current Mac's Apple TVs, paired or only on the network, from its last answer to `/api/tv`.
    private(set) var all: [TV] = []
    /// The TVs that play songs: the paired ones.
    var tvs: [TV] { all.filter(\.paired) }
    /// The pairing that runs on the current Mac, from this device or another one.
    private(set) var pairing: Pairing?
    private(set) var notice: Notice?
    /// The speakers that the current Mac sees.
    private(set) var speakers: [Speaker] = []
    /// The TV that the Output menu picked last, among `tvs`.
    private var pickedID: String?
    /// The TV that plays the songs while the output is the TV.
    var current: TV? { tvs.first { $0.id == pickedID } ?? tvs.first }

    /// Where the song is on the TV, from its last report, in the form of the Mac's playback, which the player reads the
    /// same way for both.
    @ObservationIgnored private(set) var playback: MacPlayback?

    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored private var channel: TVChannel?
    @ObservationIgnored private var channelTV: String?
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var services: [NWBrowser.Result] = []
    @ObservationIgnored private var listedMac: String?
    @ObservationIgnored private var listedAt: Date?
    @ObservationIgnored private var listing: Task<Void, Never>?
    /// A Pair, PIN or Cancel waits for the Mac's answer, which a listing that answers meanwhile mustn't undo.
    @ObservationIgnored private var acting = 0
    @ObservationIgnored private var connecting: (tv: String, task: Task<TVChannel, Error>)?
    /// The Mac's id of the song that plays on the TV, so the reports about the song before it are left out.
    @ObservationIgnored private var entry: String?
    @ObservationIgnored private var endReported = false
    @ObservationIgnored private var endTaken = false
    /// The last song handed to the TV, which goes again to a TV that connects again and plays something else.
    @ObservationIgnored private var lastPlay: TVHandoff.Play?
    /// The Mac that has the song on the TV, and the Mac's id of the song, for the waveform on the iPhone.
    var source: (mac: MacInfo, entry: String)? { lastPlay.map { ($0.mac, $0.song.entry) } }
    /// The title of the song on the TV, which the player's song has once it is handed over.
    var title: String? { lastPlay?.song.title }
    @ObservationIgnored private var resyncing = false
    /// The player's id of the song on the TV.
    @ObservationIgnored private(set) var songID: String?
    /// The entry of the song whose end made the player go to the next one.
    @ObservationIgnored private var endedEntry: String?
    /// The songs that the TV can go on to without the iPhone, with the ids of the songs that they were made for.
    @ObservationIgnored var following: (ids: [String], songs: [TVHandoff.Following]) = ([], [])
    /// The lyrics sent last, so the same ones go out once.
    @ObservationIgnored private var lastLyrics: TVHandoff.Lyrics?
    /// How many changes the Siri Remote made on the TV, as its last report counted them, nil before the first report of
    /// a connection.
    @ObservationIgnored private var remoteSeen: Int?
    /// The songs that the Siri Remote can go to, as the TV last got them.
    @ObservationIgnored private var sentQueue: TVHandoff.Queue?
    /// The failure of the last report, so a failure that every report repeats shows once, and its pill stays dismissed.
    @ObservationIgnored private var lastFailure: TVHandoff.Failure?

    /// `--mock-tv` lists a paired TV named TV without a Mac, for screenshots of the Output menu with the mock songs.
    /// `--mock-tv=unpaired` adds Living Room, which isn't paired, and `--mock-tv=pin` shows Living Room's PIN field. The
    /// mock pairing takes any PIN except 0000, which fails as a wrong PIN.
    let mocked: Bool

    init() {
        let mock = ProcessInfo.processInfo.arguments.lazy.compactMap { argument -> String? in
            if argument == "--mock-tv" { return "paired" }
            return argument.hasPrefix("--mock-tv=") ? String(argument.dropFirst(10)) : nil
        }.first
        mocked = mock != nil
        guard let mock else { return }
        all = [TV(id: "mock-tv", name: "TV", model: "AppleTV14,1", paired: true, found: true)]
        if mock == "unpaired" || mock == "pin" {
            all.append(TV(id: "mock-living-room", name: "Living Room", model: "AppleTV11,1", paired: false, found: true))
        }
        speakers = [Speaker(id: "mock-pod", name: "HomePod"), Speaker(id: "mock-kitchen", name: "Kitchen")]
        if mock == "pin" { pairing = Pairing(tv: "mock-living-room", phase: .pin) }
    }

    // MARK: The Mac's TVs

    /// Asks the current Mac for its Apple TVs, at most once a minute, since the Mac looks for them on the network for 2
    /// seconds before it answers.
    func refreshIfStale(_ macLink: MacLink?) {
        guard let macLink, let mac = macLink.current else { return }
        guard listedMac != mac.id || Date().timeIntervalSince(listedAt ?? .distantPast) > 60 else { return }
        Task { await refresh(macLink) }
    }

    /// Asks the current Mac for its Apple TVs and the pairing that runs, or waits for the listing that is asked for
    /// already. A failed answer keeps the TVs from the last one.
    func refresh(_ macLink: MacLink?) async {
        guard !mocked, let macLink, let mac = macLink.current else { return }
        if listedMac != mac.id {
            listedMac = mac.id
            listedAt = nil
            all = []
            speakers = []
            pairing = nil
            notice = nil
        }
        if let listing { return await listing.value }
        listedAt = Date()
        let task = Task { @MainActor [weak self] in
            defer { self?.listing = nil }
            do {
                let answer: Listing = try await macLink.get("/api/tv", mac: mac, timeout: 10)
                guard let self, self.listedMac == mac.id else { return }
                guard self.choosing == 0 else { return }
                if answer.tvs != self.all { self.all = answer.tvs }
                if let speakers = answer.speakers, speakers != self.speakers { self.speakers = speakers }
                guard self.acting == 0 else { return }
                let pairing = answer.pairing.flatMap { wire in
                    Pairing.Phase(rawValue: wire.phase).map { Pairing(tv: wire.tv, phase: $0, error: wire.error) }
                }
                if pairing != self.pairing { self.pairing = pairing }
            } catch {
                // A Mac without Apple TV support answers 404, and one that is away doesn't answer.
                log.info("no TVs from \(mac.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        listing = task
        await task.value
    }

    // MARK: Pairing

    /// Pair on a TV's row: the Mac connects to the TV, which shows its PIN once the Mac answers.
    func startPairing(_ tv: TV) async {
        acting += 1
        defer { acting -= 1 }
        notice = nil
        pairing = Pairing(tv: tv.id, phase: .connecting)
        if mocked {
            try? await Task.sleep(for: .milliseconds(800))
            if pairing?.tv == tv.id { pairing = Pairing(tv: tv.id, phase: .pin) }
            return
        }
        let error = await ask("/api/tv/pair", ["tv": tv.id], timeout: 35)
        // Cancel on another row or device ended this pairing meanwhile.
        guard pairing?.tv == tv.id else { return }
        pairing = error.map { Pairing(tv: tv.id, phase: .failed, error: $0) } ?? Pairing(tv: tv.id, phase: .pin)
    }

    /// Pair beside the PIN field: the Mac sends the PIN to the TV. True once the TV is paired.
    func submitPIN(_ pin: String, for tv: TV) async -> Bool {
        acting += 1
        defer { acting -= 1 }
        pairing = Pairing(tv: tv.id, phase: .finishing)
        let error: String?
        if mocked {
            try? await Task.sleep(for: .milliseconds(800))
            error = pin == "0000" ? String(localized: "Wrong PIN") : nil
        } else {
            error = await ask("/api/tv/pin", ["pin": pin], timeout: 30)
        }
        guard pairing?.tv == tv.id else { return false }
        if let error {
            pairing = Pairing(tv: tv.id, phase: .failed, error: error)
            return false
        }
        pairing = nil
        replace(tv, paired: true)
        // The Mac lists the TV under the identifier of its Keychain item from now on, which pairing can change.
        if let macLink = model?.macLink { Task { await refresh(macLink) } }
        return true
    }

    /// Cancel beside the PIN field: the pairing ends on the Mac, and the TV hides its PIN.
    func cancelPairing() {
        pairing = nil
        guard !mocked else { return }
        Task { _ = await ask("/api/tv/cancel", [:], timeout: 10) }
    }

    /// Unpair on a paired TV's row. A failure shows under the row, and Unpair stays there.
    func unpair(_ tv: TV) async {
        acting += 1
        defer { acting -= 1 }
        notice = nil
        let error = mocked ? nil : await ask("/api/tv/unpair", ["tv": tv.id], timeout: 10)
        if let error {
            notice = Notice(tv: tv.id, text: error)
            return
        }
        if pickedID == tv.id { pickedID = nil }
        if tv.found { replace(tv, paired: false) } else { all.removeAll { $0.id == tv.id } }
    }

    /// A speaker is on its way to the Mac, whose listing from before it mustn't undo the pick.
    @ObservationIgnored private var choosing = 0

    /// Picks the speaker for music on a paired TV, or none to leave the TV on its own. The TV switches at once while it
    /// plays Muskey's music.
    func choose(_ speaker: Speaker?, for tv: TV) async {
        guard let index = all.firstIndex(where: { $0.id == tv.id }) else { return }
        let before = all[index].speaker
        all[index].speaker = speaker
        all[index].speakerError = nil
        guard !mocked else { return }
        choosing += 1
        defer { choosing -= 1 }
        var body = ["tv": tv.id, "now": connected(to: tv) && playback?.playing == true ? "true" : "false"]
        if let speaker {
            body["speaker"] = speaker.id
            body["name"] = speaker.name
        }
        let (answered, error) = await reply("/api/tv/speaker", body, timeout: 25)
        guard let error, let index = all.firstIndex(where: { $0.id == tv.id }) else { return }
        // The Mac keeps a pick that the TV didn't take yet. A pick that never reached the Mac is taken back.
        if !answered { all[index].speaker = before }
        all[index].speakerError = error
    }

    private func replace(_ tv: TV, paired: Bool) {
        guard let index = all.firstIndex(where: { $0.id == tv.id }) else { return }
        all[index] = TV(id: tv.id, name: tv.name, model: tv.model, paired: paired, found: tv.found)
    }

    /// A POST about pairing to the current Mac, which answers `{"ok": …, "error": …}`. Returns the reason when it
    /// failed, or nil.
    private func ask(_ path: String, _ json: [String: Any], timeout: TimeInterval) async -> String? {
        await reply(path, json, timeout: timeout, failure: String(localized: "Pairing failed")).error
    }

    /// The same, with whether the Mac took the request at all.
    private func reply(_ path: String, _ json: [String: Any], timeout: TimeInterval,
                       failure: String = String(localized: "Couldn't set the speaker")) async -> (answered: Bool, error: String?) {
        guard let macLink = model?.macLink, let mac = macLink.current else { return (false, String(localized: "No Mac")) }
        do {
            let (data, _) = try await macLink.call(path, method: "POST", json: json, mac: mac, timeout: timeout, asks: true)
            let answer = try JSONDecoder().decode(Opened.self, from: data)
            return (true, answer.ok ? nil : answer.error ?? failure)
        } catch {
            log.error("\(path, privacy: .public) on \(mac.name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            // The errors' own descriptions are sentences for the log. A Mac that answers 404 is older than pairing
            // from a phone.
            if MacLink.dropped(error) || SongsFailure.of(error) == .notReachable { return (false, String(localized: "\(mac.name) not reachable")) }
            if SongsFailure.of(error) == .pairAgain { return (false, SongsFailure.pairAgain.text) }
            return (false, failure)
        }
    }

    func pick(_ tv: TV) { pickedID = tv.id }

    func connected(to tv: TV) -> Bool { channel?.phase == .ready && channelTV == tv.id }

    // MARK: Playing

    /// Hands the song to the TV, after opening Muskey there and connecting when the TV isn't connected.
    func play(_ song: TVHandoff.Song, id: String, mac: MacInfo, base: URL?, position: Double, playing: Bool, changes: TVHandoff.Changes,
              level: TVHandoff.Level, on tv: TV, macLink: MacLink) async throws {
        let channel = try await connect(to: tv, opening: mac, macLink: macLink, seconds: Self.findSeconds)
        let after = endedEntry
        endedEntry = nil
        entry = song.entry
        songID = id
        endReported = false
        endTaken = false
        resyncing = false
        lastFailure = nil
        playback = MacPlayback(song: song.entry, title: song.title, playing: false, position: position,
                               duration: song.duration > 0 ? song.duration : nil, speed: changes.speed, shift: changes.semitones, at: Date())
        let play = TVHandoff.Play(mac: mac, base: base?.absoluteString, song: song, position: position, playing: playing, changes: changes,
                                  shelves: model?.library.tvShelves, fade: model?.settings.songFade,
                                  pauseFade: model?.settings.pauseFade, level: level, turn: .random(in: 1 ... 1 << 50), after: after)
        lastPlay = play
        channel.send(TVHandoff.Message(play: play))
        // The iPhone can lock at any moment, so the songs after this one go along.
        if let model { sendQueue(model.tvQueue) }
        // A play hides the lyrics on the TV, which get them again while the iPhone shows them.
        lastLyrics = nil
        model?.tvLyricsChanged()
    }

    /// The lyrics that the iPhone shows, or none.
    func sendLyrics(_ lyrics: TVHandoff.Lyrics) {
        guard lyrics != lastLyrics, let channel else { return }
        lastLyrics = lyrics
        channel.send(TVHandoff.Message(lyrics: lyrics))
    }

    /// Sends a command of the player face, and moves the playback ahead of the TV's next report, so the time on screen
    /// doesn't jump back.
    func send(_ control: TVHandoff.Control, seconds: Double? = nil) {
        if var current = playback {
            current.position = seconds ?? current.heard(output: .tv)
            if control == .play { current.playing = true }
            if control == .pause { current.playing = false }
            current.at = Date()
            playback = current
        }
        channel?.send(TVHandoff.Message(control: control, seconds: seconds))
    }

    /// The key, the tempo, the loop or the instruments changed. The time on screen moves on at the new tempo from now.
    func sendChanges(_ changes: TVHandoff.Changes) {
        if var current = playback {
            current.position = current.heard(output: .tv)
            current.speed = changes.speed
            current.shift = changes.semitones
            current.at = Date()
            playback = current
        }
        // A TV that connects again and plays another song gets the song with these changes.
        lastPlay?.changes = changes
        channel?.send(TVHandoff.Message(changes: changes))
    }

    /// Loudness normalization was turned on or off, or the loudness of the song was found.
    func sendLevel(_ level: TVHandoff.Level) {
        lastPlay?.level = level
        channel?.send(TVHandoff.Message(level: level))
    }

    /// Asks the TV to have the instruments separated again, after they failed.
    func retryStems() {
        channel?.send(TVHandoff.Message(retryStems: true))
    }

    /// The song stops on the TV, which waits for an iPhone again, and the connection closes.
    func stop() {
        channel?.send(TVHandoff.Message(control: .stop))
        // The stop goes out before the connection closes.
        let closing = channel
        closing?.onClose = nil
        channel = nil
        channelTV = nil
        entry = nil
        songID = nil
        endedEntry = nil
        following = ([], [])
        lastPlay = nil
        playback = nil
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            closing?.close()
        }
    }

    /// The song stopped on the TV without a report, as after the connection ended: the time on screen stands still.
    func standStill() {
        guard var current = playback else { return }
        current.position = current.heard(output: .tv)
        current.playing = false
        current.at = Date()
        playback = current
    }

    /// True once, when the song on the TV played to its end.
    func songEnded() -> Bool {
        guard endReported, !endTaken else { return false }
        endTaken = true
        endedEntry = entry
        return true
    }

    /// Connects again to the TV that played the song, without opening Muskey there, after the connection ended while
    /// the iPhone was in the background. The TV's next report says whether it still plays the song.
    func reconnect(within seconds: Double) async -> Bool {
        guard let tv = current, entry != nil else { return false }
        guard let channel = try? await connect(to: tv, opening: nil, macLink: nil, seconds: seconds) else { return false }
        resyncing = true
        channel.send(TVHandoff.Message(hello: true))
        return true
    }

    // MARK: Connection

    /// Connects to the TV, or waits for the connection that runs already, so a song picked while the TV is looked for
    /// doesn't start a second search.
    private func connect(to tv: TV, opening mac: MacInfo?, macLink: MacLink?, seconds: Double) async throws -> TVChannel {
        if let channel, channel.phase == .ready, channelTV == tv.id { return channel }
        if let connecting, connecting.tv == tv.id { return try await connecting.task.value }
        let task = Task { @MainActor in try await search(tv, opening: mac, macLink: macLink, seconds: seconds) }
        connecting = (tv.id, task)
        defer { if connecting?.tv == tv.id { connecting = nil } }
        return try await task.value
    }

    private func search(_ tv: TV, opening mac: MacInfo?, macLink: MacLink?, seconds: Double) async throws -> TVChannel {
        drop()
        startBrowsing()
        defer { stopBrowsing() }
        if let mac, let macLink {
            // Muskey may run on the TV already, so its service is looked for while the Mac opens it.
            Task { @MainActor in
                do {
                    let data = try await macLink.post("/api/tv/open", ["tv": tv.id], mac: mac)
                    if let opened = try? JSONDecoder().decode(Opened.self, from: data), !opened.ok {
                        log.error("\(mac.name, privacy: .public) didn't open Muskey on \(tv.name, privacy: .public): \(opened.error ?? "", privacy: .public)")
                    }
                } catch {
                    log.error("open on \(tv.name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            try Task.checkCancellation()
            if let endpoint = endpoint(for: tv) {
                let channel = TVChannel(NWConnection(to: endpoint, using: .tcp))
                channel.start()
                if await channel.waitUntilReady(seconds: max(0.5, min(4, deadline.timeIntervalSinceNow))) {
                    adopt(channel, tv: tv)
                    log.notice("connected to \(tv.name, privacy: .public)")
                    return channel
                }
            }
            try await Task.sleep(for: .milliseconds(300))
        }
        throw Failure.notFound(tv.name)
    }

    /// The TV's service: the one with the TV's name, or the only Muskey on a TV on the network, since Bonjour can name
    /// the service differently from the name that the Mac lists, as "TV (2)".
    private func endpoint(for tv: TV) -> NWEndpoint? {
        let named = services.first { result in
            if case let .service(name, _, _, _) = result.endpoint { return name.caseInsensitiveCompare(tv.name) == .orderedSame }
            return false
        }
        if let named { return named.endpoint }
        return services.count == 1 ? services[0].endpoint : nil
    }

    private func startBrowsing() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjour(type: TVHandoff.serviceType, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated { self?.services = Array(results) }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    private func stopBrowsing() {
        browser?.cancel()
        browser = nil
        services = []
    }

    private func adopt(_ channel: TVChannel, tv: TV) {
        self.channel = channel
        channelTV = tv.id
        remoteSeen = nil
        sentQueue = nil
        channel.onMessage = { [weak self, weak channel] message in
            guard let self, self.channel === channel else { return }
            if let request = message.request { model?.tvRequested(request) }
            if let pick = message.pick { model?.tvPicked(pick) }
            if let move = message.lyricsMove, move.entry == source?.entry { model?.tvMovedLyrics(move) }
            if let report = message.report { received(report) }
        }
        channel.onClose = { [weak self, weak channel] in
            guard let self, self.channel === channel else { return }
            self.channel = nil
            channelTV = nil
            log.notice("connection to \(tv.name, privacy: .public) ended")
            model?.tvClosed()
        }
    }

    private func drop() {
        guard let channel else { return }
        channel.onClose = nil
        channel.close()
        self.channel = nil
        channelTV = nil
    }

    /// The TV went on to another song of the list since the last play, while the iPhone was away: the player takes it.
    private func follow(_ report: TVHandoff.Report) -> Bool {
        guard let id = report.movedTo, let now = report.entry, now != entry, report.turn != nil, report.turn == lastPlay?.turn,
              let moved = following.songs.first(where: { $0.id == id && $0.song.entry == now }), model?.tvMovedOn(to: id) == true else { return false }
        log.notice("the TV went on to another song")
        entry = now
        songID = id
        resyncing = false
        endReported = false
        endTaken = false
        endedEntry = nil
        lastFailure = nil
        lastPlay?.song = moved.song
        if let mac = moved.mac {
            lastPlay?.mac = mac
            lastPlay?.base = nil
        }
        lastPlay?.changes = report.changes ?? moved.changes
        lastPlay?.level?.gain = moved.gain
        lastLyrics = nil
        playback = nil
        if let changes = report.changes { model?.tvRemoteChanged(changes, locks: report.locks) }
        remoteSeen = report.remoteChanges ?? 0
        return true
    }

    private func received(_ report: TVHandoff.Report) {
        guard entry != nil else { return }
        let followed = follow(report)
        guard let entry else { return }
        if resyncing {
            resyncing = false
            // The TV plays another song, or waits after it was opened again: the song goes to it again from the moment
            // that the player face shows.
            if report.entry != entry, report.movedTo == nil, var play = lastPlay, play.song.entry == entry {
                play.position = playback?.heard(output: .tv) ?? play.position
                play.playing = playback?.playing ?? play.playing
                channel?.send(TVHandoff.Message(play: play))
                lastLyrics = nil
                model?.tvLyricsChanged()
                return
            }
        }
        guard report.entry == entry else { return }
        // The Siri Remote changed something on the TV since the report before: the player takes it.
        let remote = report.remoteChanges ?? 0
        let adopted = remoteSeen.map { remote > $0 } == true && report.changes != nil
        if adopted, let changes = report.changes {
            lastPlay?.changes = changes
            model?.tvRemoteChanged(changes, locks: report.locks)
        }
        remoteSeen = remote
        syncRemote(report, adopted: adopted)
        // The iPhone's changes win over the report's until the TV took them, so the time on screen doesn't jump back.
        let changes = lastPlay?.changes ?? report.changes
        playback = MacPlayback(song: report.entry, title: playback?.title ?? lastPlay?.song.title, playing: report.playing, position: report.position,
                               duration: report.duration ?? playback?.duration, speed: changes?.speed ?? 1, shift: changes?.semitones ?? 0,
                               separating: report.separating, at: Date())
        playback?.stemsFailure = report.stemsFailed == true ? TVOutput.stemsFailure : nil
        // A report that waited while the iPhone was away can tell of an end that the TV has moved past since.
        if report.ended { endReported = true } else if !endTaken { endReported = false }
        let repeated = report.failure != nil && report.failure == lastFailure
        lastFailure = report.failure
        if !repeated { model?.tvReported(report) }
        if followed { model?.tvLyricsChanged() }
    }

    private func sendQueue(_ queue: TVHandoff.Queue) {
        guard queue != sentQueue, let channel else { return }
        sentQueue = queue
        channel.send(TVHandoff.Message(queue: queue))
    }

    /// The TV gets the songs that its Siri Remote can go to whenever they change, and the iPhone's locks when they
    /// differ from the TV's, unless the Siri Remote just changed them. A TV that doesn't report locks doesn't get them.
    private func syncRemote(_ report: TVHandoff.Report, adopted: Bool) {
        guard let model, let channel else { return }
        // While the next song is on its way to the TV, the player is a song ahead.
        if songID == model.player.song?.id { sendQueue(model.tvQueue) }
        let locks = model.tvLocks
        if let theirs = report.locks, theirs != locks, !adopted { channel.send(TVHandoff.Message(locks: locks)) }
    }
}

extension Library {
    /// The albums of the top shelf with the time each was put there, and the hidden albums, newest first, which a play
    /// on an Apple TV carries for the TV's library.
    var tvShelves: TVHandoff.Shelves {
        var top: [String: Double] = [:]
        for album in artists.lazy.flatMap(\.albums) {
            if let time = shelved(album) { top[album.id] = time }
        }
        return TVHandoff.Shelves(top: top, hidden: hidden.albumOrder, marks: sharedShelfMarks())
    }
}
