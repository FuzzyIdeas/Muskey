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
    }

    private struct Listing: Decodable {
        let tvs: [TV]
    }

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

    /// Muskey on the TV gets this long to show up on the network after the Mac opens it.
    static let findSeconds = 12.0

    /// The current Mac's paired TVs, from its last answer to `/api/tv`.
    private(set) var tvs: [TV] = []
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
    @ObservationIgnored private var connecting: (tv: String, task: Task<TVChannel, Error>)?
    /// The Mac's id of the song that plays on the TV, so the reports about the song before it are left out.
    @ObservationIgnored private var entry: String?
    @ObservationIgnored private var endReported = false
    @ObservationIgnored private var endTaken = false
    /// The last song handed to the TV, which goes again to a TV that connects again and plays something else.
    @ObservationIgnored private var lastPlay: TVHandoff.Play?
    @ObservationIgnored private var resyncing = false
    /// The failure of the last report, so a failure that every report repeats shows once, and its pill stays dismissed.
    @ObservationIgnored private var lastFailure: TVHandoff.Failure?

    /// `--mock-tv` lists a TV named TV without a Mac, for screenshots of the Output menu with the mock songs.
    let mocked = ProcessInfo.processInfo.arguments.contains("--mock-tv")

    init() {
        if mocked { tvs = [TV(id: "mock-tv", name: "TV", model: "AppleTV14,1", paired: true, found: true)] }
    }

    // MARK: The Mac's TVs

    /// Asks the current Mac for its Apple TVs, at most once a minute, since the Mac looks for them on the network for 2
    /// seconds before it answers. A failed answer keeps the TVs from the last one.
    func refreshIfStale(_ macLink: MacLink?) {
        guard let macLink, let mac = macLink.current else { return }
        if listedMac != mac.id {
            listedMac = mac.id
            listedAt = nil
            tvs = []
        }
        guard listing == nil, Date().timeIntervalSince(listedAt ?? .distantPast) > 60 else { return }
        listedAt = Date()
        listing = Task { @MainActor [weak self] in
            defer { self?.listing = nil }
            do {
                let answer: Listing = try await macLink.get("/api/tv", mac: mac, timeout: 10)
                guard let self, self.listedMac == mac.id else { return }
                let paired = answer.tvs.filter(\.paired)
                if paired != self.tvs { self.tvs = paired }
            } catch {
                // A Mac without Apple TV support answers 404, and one that is away doesn't answer.
                log.info("no TVs from \(mac.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func pick(_ tv: TV) { pickedID = tv.id }

    func connected(to tv: TV) -> Bool { channel?.phase == .ready && channelTV == tv.id }

    // MARK: Playing

    /// Hands the song to the TV, after opening Muskey there and connecting when the TV isn't connected.
    func play(_ song: TVHandoff.Song, mac: MacInfo, base: URL?, position: Double, playing: Bool, on tv: TV, macLink: MacLink) async throws {
        let channel = try await connect(to: tv, opening: mac, macLink: macLink, seconds: Self.findSeconds)
        entry = song.entry
        endReported = false
        endTaken = false
        resyncing = false
        lastFailure = nil
        playback = MacPlayback(song: song.entry, title: song.title, playing: false, position: position,
                               duration: song.duration > 0 ? song.duration : nil, speed: 1, shift: 0, at: Date())
        let play = TVHandoff.Play(mac: mac, base: base?.absoluteString, song: song, position: position, playing: playing)
        lastPlay = play
        channel.send(TVHandoff.Message(play: play))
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

    /// The song stops on the TV, which waits for an iPhone again, and the connection closes.
    func stop() {
        channel?.send(TVHandoff.Message(control: .stop))
        // The stop goes out before the connection closes.
        let closing = channel
        closing?.onClose = nil
        channel = nil
        channelTV = nil
        entry = nil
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
        channel.onMessage = { [weak self, weak channel] message in
            guard let self, self.channel === channel, let report = message.report else { return }
            received(report)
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

    private func received(_ report: TVHandoff.Report) {
        guard let entry else { return }
        if resyncing {
            resyncing = false
            // The TV plays another song, or waits after it was opened again: the song goes to it again from the moment
            // that the player face shows.
            if report.entry != entry, var play = lastPlay, play.song.entry == entry {
                play.position = playback?.heard(output: .tv) ?? play.position
                play.playing = playback?.playing ?? play.playing
                channel?.send(TVHandoff.Message(play: play))
                return
            }
        }
        guard report.entry == entry else { return }
        playback = MacPlayback(song: report.entry, title: playback?.title, playing: report.playing, position: report.position,
                               duration: report.duration ?? playback?.duration, speed: 1, shift: 0, at: Date())
        if report.ended { endReported = true }
        let repeated = report.failure != nil && report.failure == lastFailure
        lastFailure = report.failure
        if !repeated { model?.tvReported(report) }
    }
}
