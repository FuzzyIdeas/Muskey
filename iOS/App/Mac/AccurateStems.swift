import Foundation
import os
import UIKit

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Accurate")

extension MacWire {
    /// What a Mac answers on `/api/accurate`: whether it has the accurate separation model, how many seconds it takes
    /// for each second of a song, and its separation, which runs for one song at a time.
    struct Accurate: Codable, Sendable {
        var installed: Bool
        /// The size of the model's download in bytes, while the Mac can run the separation but doesn't have the model
        /// yet. It downloads the model when a separation starts. Older Macs leave it out.
        var modelSize: Int?
        var secondsPerSecond: Double
        var job: AccurateJob?
        /// "busy" in the answer of a start while the Mac separates another song.
        var error: String?
    }

    struct AccurateJob: Codable, Equatable, Sendable {
        enum State: String, Sendable {
            /// `paused`: the Mac's process ended before the song was done, and Resume goes on from where it was.
            /// `model`: the Mac downloads the separation model, and separates the song once it is installed.
            case running, waiting, paused, done, failed, stopped, model
            /// The separation holds the Mac's one place for a separation.
            var holds: Bool { self == .running || self == .waiting || self == .paused || self == .model }
        }

        /// The song's id in the Mac's folders, or the content hash of a song that the iPhone sent.
        var song: String?
        var hash: String?
        var name: String
        /// `running`, `waiting`, `paused`, `done`, `failed`, `stopped` or `model`, kept as text so that a state that a newer Mac adds
        /// doesn't make the whole answer unreadable.
        var state: String
        var progress: Double
        var secondsLeft: Double?
        var started: Double
        var error: String?

        /// The state, or running for one that this version doesn't know.
        var phase: State { State(rawValue: state) ?? .running }
    }
}

extension MacLink {
    enum AccurateStart {
        /// The Mac started the separation, or has it running or done for the song already.
        case started(MacWire.Accurate)
        /// The Mac separates another song.
        case busy(MacWire.Accurate)
        /// The Mac doesn't know the hash: the song is sent first.
        case needsSong
    }

    /// How the accurate separation goes on a Mac. A Mac that didn't answer fails at once, unless the request `asks`.
    func accurate(on mac: MacInfo, asks: Bool = false) async throws -> MacWire.Accurate {
        try await get("/api/accurate", mac: mac, timeout: 8, asks: asks)
    }

    /// Starts the accurate separation of a song on a Mac, by its id there (`song`) or by the hash of the iPhone's file.
    func startAccurate(_ body: [String: Any], on mac: MacInfo) async throws -> AccurateStart {
        do {
            return try .started(await post("/api/accurate", body, mac: mac, asks: true))
        } catch let Failure.mac(text) {
            if text.localizedCaseInsensitiveContains("Send the song") { return .needsSong }
            // The busy answer is the Mac's status with the error added, which `call` hands over as the text.
            if let data = text.data(using: .utf8), let status = try? JSONDecoder().decode(MacWire.Accurate.self, from: data), status.error == "busy" {
                return .busy(status)
            }
            throw Failure.mac(text)
        }
    }

    /// Stops the accurate separation that runs or is paused on a Mac, which throws its progress away.
    func cancelAccurate(on mac: MacInfo) async throws {
        _ = try await call("/api/accurate/cancel", method: "POST", mac: mac, timeout: 8, asks: true)
    }

    /// Resumes a paused separation on a Mac, from the last window that it finished.
    func resumeAccurate(on mac: MacInfo) async throws {
        _ = try await call("/api/accurate/resume", method: "POST", mac: mac, timeout: 8, asks: true)
    }

    /// Sends a song of the iPhone to a Mac for the accurate separation. The Mac keeps it without separating it the
    /// usual way.
    func sendForAccurate(_ file: URL, hash: String, mac: MacInfo, progress: @escaping @Sendable (Double) -> Void) async throws {
        let name = file.lastPathComponent
        _ = try await transfer(mac, asks: true) { [self] route in
            var request = makeRequest("/api/separate/upload", method: "PUT", mac: mac, route: route)
            request.setValue(hash, forHTTPHeaderField: "X-Content-Hash")
            request.setValue(name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "song", forHTTPHeaderField: "X-File-Name")
            request.setValue("accurate", forHTTPHeaderField: "X-Muskey-Keep")
            return try await MacTransfer.upload(request, from: file, progress: progress)
        }
    }

    /// Downloads the stems of the accurate separation into `target`, packed as AAC on the way, and unpacks them there.
    func downloadAccurate(_ query: [URLQueryItem], from mac: MacInfo, to target: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let (result, _) = try await transfer(mac) { [self] route in
            try await MacTransfer.download(makeRequest("/api/accurate/file", query: query + Self.packedQuery, mac: mac, route: route), to: target,
                                           progress: progress)
        }
        try await unpackStems(at: target, bytes: result.bytes)
    }
}

/// Run More Accurate Stem Separation on the iPhone and iPad. A paired Mac separates one song with its accurate model
/// into twelve instruments and Other, which takes 10 to 30 minutes, in a process of its own that goes on after Muskey
/// quits on either device. The iPhone keeps what it asked for between launches, asks the Mac how it goes while the app
/// runs (in front, in the background while a song plays, and in the background refresh that iOS gives it), and
/// downloads the stems once they are done. From then on they play in place of the live stems for that song. The
/// separation shows in the player of its song, in a pill on the songs face, and in a Live Activity
/// (`SeparationActivity`) on the Lock Screen and in the Dynamic Island.
@MainActor @Observable
final class AccurateStems {
    /// What a Mac said last about the accurate separation.
    struct MacState: Equatable {
        var installed: Bool
        /// The size of the model's download, while the Mac doesn't have the model.
        var modelSize: Int?
        var secondsPerSecond: Double
        var job: MacWire.AccurateJob?
        var asked: Date
    }

    /// The separation that this iPhone asked a Mac for, kept between launches until its stems are downloaded or it is
    /// stopped. A failure stays until Retry, or until another song plays.
    struct Request: Codable, Equatable {
        var macID: String
        var songID: String
        var memoryKey: String
        var title: String
        /// The song's id in the Mac's folders, or the content hash of the file that the iPhone sends.
        var macSong: String?
        var hash: String?
        /// The last progress that the Mac gave, which shows at the next launch until the Mac answers.
        var progress: Double = 0
        var secondsLeft: Double?
        var failure: String?
        /// The song that the Mac separated instead, when it was busy.
        var busyWith: String?
        /// The Mac's process ended before the song was done, and the separation waits for Resume.
        var paused: Bool?
    }

    enum Phase: Equatable {
        /// The song is sent to the Mac first.
        case sending(Double)
        /// The Mac downloads the separation model first.
        case model(Double)
        /// The Mac separates the song: how far along, and the seconds left once the Mac knows them.
        case separating(progress: Double, secondsLeft: Double?)
        /// The Mac waits while it separates the song that it plays, and goes on after it.
        case waiting(progress: Double)
        /// The Mac's process ended before the song was done (a crash, a restart of the Mac), and Resume goes on.
        case paused(progress: Double)
        /// The stems are downloaded to the iPhone.
        case downloading(Double)
        case failed(String)
        /// The Mac separates another song, named here.
        case busy(String)

        var progress: Double {
            switch self {
            case let .sending(value), let .model(value), let .downloading(value): value
            case let .separating(value, _), let .waiting(value), let .paused(value): value
            case .failed, .busy: 0
            }
        }
    }

    /// The finer stems that the accurate separation gives besides Other, which the Mac names "12 instruments" too.
    static let instruments = Stem.accurate.count - 1

    weak var model: AppModel?
    private(set) var macs: [String: MacState] = [:]
    private(set) var request: Request? { didSet { if request != oldValue { save() } } }
    private(set) var phase: Phase? { didSet { if phase != oldValue { SeparationActivity.shared.sync(self) } } }
    /// The Mac didn't answer the last question about the separation.
    private(set) var unreachable = false
    @ObservationIgnored private var poller: Task<Void, Never>?
    /// The song that is sent, the start, or the download: the polls wait while one runs.
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private let defaults: UserDefaults
    private static let key = "accurateStemsRequest"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        request = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Request.self, from: $0) }
        if let request {
            phase = request.failure.map { .failed($0) } ?? request.busyWith.map { .busy($0) }
                ?? (request.paused == true ? .paused(progress: request.progress) : .separating(progress: request.progress, secondsLeft: request.secondsLeft))
        }
    }

    /// Starts asking the Mac about a separation that was asked for before the app quit, and asks again each time the app
    /// comes to the front.
    func start(_ model: AppModel) {
        self.model = model
        observer = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let song = self.model?.player.song { self.refresh(for: song, force: true) }
                // An activity that iOS refused while the app was in the background starts now.
                SeparationActivity.shared.sync(self)
                self.poll()
            }
        }
        SeparationActivity.shared.attach(self)
        poll()
    }

    private var link: MacLink? { model?.macLink }

    /// The Mac that separates the song that was asked for.
    var requestMac: MacInfo? { request.flatMap { request in link?.macs.first { $0.id == request.macID } } }

    /// The song that was asked for, from the library, for the songs face's pill and its tap.
    var requestSong: Song? {
        guard let request, let library = model?.library else { return nil }
        return library.song(id: request.songID) ?? library.allSongs.first { $0.memoryKey == request.memoryKey }
    }

    /// The song's tags changed, which changes its id and key: the separation that runs for it keeps showing, and its
    /// stems are kept under the new key.
    func retagged(from old: Song, to new: Song) {
        guard var request, request.songID == old.id || request.memoryKey == old.memoryKey else { return }
        request.songID = new.id
        request.memoryKey = new.memoryKey
        request.title = new.title
        self.request = request
    }

    private func save() {
        if let request, let data = try? JSONEncoder().encode(request) {
            defaults.set(data, forKey: Self.key)
        } else {
            defaults.removeObject(forKey: Self.key)
        }
    }

    // MARK: The song that plays

    /// The Mac that separates `song`: the Mac whose folders have it, or for a song of the iPhone, the Mac that the songs
    /// face shows. A song that only streams from a Mac has no file to separate.
    func mac(for song: Song) -> MacInfo? {
        guard let link, !song.isStream else { return nil }
        if let id = song.macID { return link.macs.first { $0.id == id } }
        return link.current
    }

    /// The separation of `song`, while there is one.
    func phase(of song: Song) -> Phase? {
        guard model != nil, let request, request.songID == song.id || request.memoryKey == song.memoryKey else { return nil }
        return phase
    }

    /// The song has the stems of the accurate separation on the iPhone.
    func hasStems(_ song: Song) -> Bool { FileManager.default.fileExists(atPath: StemsCacheFile.accurateURL(key: song.memoryKey).path) }

    /// For UI tests and screenshots: `--accurate-offer` offers the separation of every song, as a Mac with the model
    /// would.
    private static let mockOffer = ProcessInfo.processInfo.arguments.contains("--mock")
        && ProcessInfo.processInfo.arguments.contains("--accurate-offer")

    /// What the instruments menu offers for `song`.
    enum Offer: Equatable {
        case run(MacInfo)
        /// The Mac separates another song, named here.
        case busy(String)
        case stop
        /// Resume and Stop for a paused separation.
        case paused
    }

    func offer(for song: Song) -> Offer? {
        if Self.mockOffer { return .run(MacInfo(id: "mock", name: "Mac", addresses: [], port: 0, key: "", https: false)) }
        if let phase = phase(of: song) {
            switch phase {
            case .failed, .busy: break
            case .paused: return unreachable ? nil : .paused
            case .sending, .model, .separating, .waiting, .downloading: return unreachable ? nil : .stop
            }
        }
        // A Mac without the model offers the separation too, and downloads the model first.
        guard let mac = mac(for: song), model?.macAnswers(mac.id) == true, let state = macs[mac.id], state.installed || (state.modelSize ?? 0) > 0,
              !hasStems(song) else { return nil }
        if let job = state.job, job.phase.holds, !matches(job, song: song, on: mac) { return .busy(job.name) }
        return .run(mac)
    }

    /// Asks the song's Mac whether it has the accurate model, at most once a minute unless `force`. A separation of the
    /// song that runs there, started on the Mac itself, shows on the iPhone from then on.
    func refresh(for song: Song, force: Bool = false) {
        guard model != nil else { return }
        if let request, request.failure != nil || request.busyWith != nil, request.songID != song.id, request.memoryKey != song.memoryKey {
            // A failure of another song goes away once a song plays.
            self.request = nil
            phase = nil
        }
        guard let link, let mac = mac(for: song), model?.macAnswers(mac.id) == true else { return }
        if !force, let asked = macs[mac.id]?.asked, Date().timeIntervalSince(asked) < 60 { return }
        Task { @MainActor [weak self] in
            guard let status = try? await link.accurate(on: mac) else { return }
            self?.take(status, from: mac)
            guard let self, self.request == nil, let job = status.job, job.phase.holds,
                  self.model?.player.song?.id == song.id, self.matches(job, song: song, on: mac)
            else { return }
            log.info("accurate: \(mac.name, privacy: .public) separates \(song.title, privacy: .public), showing it")
            self.request = Request(macID: mac.id, songID: song.id, memoryKey: song.memoryKey, title: song.title, macSong: job.song, hash: job.hash,
                                   progress: job.progress, secondsLeft: job.secondsLeft)
            self.apply(job, to: self.request!, from: mac)
            self.poll()
        }
    }

    private func take(_ status: MacWire.Accurate, from mac: MacInfo) {
        macs[mac.id] = MacState(installed: status.installed, modelSize: status.installed ? nil : status.modelSize, secondsPerSecond: status.secondsPerSecond,
                                job: status.job, asked: Date())
    }

    /// The Mac's job is the separation of `song`: by the song's id in the Mac's folders, or by its content hash.
    private func matches(_ job: MacWire.AccurateJob, song: Song, on mac: MacInfo) -> Bool {
        if let hash = job.hash, hash == song.contentHash { return true }
        guard let id = job.song, let entry = link?.libraryEntry(of: song, on: mac.id, hash: song.contentHash) else { return false }
        return entry.id == id
    }

    private func matches(_ job: MacWire.AccurateJob, _ request: Request) -> Bool {
        if let id = request.macSong, job.song == id { return true }
        if let hash = request.hash, job.hash == hash { return true }
        return false
    }

    // MARK: Starting

    /// How long the separation of the whole song takes on the Mac, with the time to send the song when the Mac doesn't
    /// have it.
    func estimate(for song: Song, on mac: MacInfo) -> TimeInterval? {
        guard let link, let state = macs[mac.id], let model else { return nil }
        let player = model.player
        let duration = player.song?.id == song.id && player.duration > 0 ? player.duration : song.duration
        var seconds = duration * state.secondsPerSecond
        if link.libraryEntry(of: song, on: mac.id, hash: song.contentHash) == nil {
            let file = model.fileOnPhone(of: song)
            let bytes = file.flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }.map(Int64.init) ?? song.size
            seconds += Double(bytes) / link.speeds.uploadBytesPerSecond(local: link.answers(mac)?.local ?? true)
        }
        return seconds
    }

    /// The size of the model's download, while the Mac doesn't have the model and downloads it when a separation starts.
    func modelSize(on mac: MacInfo) -> Int? { macs[mac.id]?.modelSize }

    /// The song isn't in the Mac's folders, so the iPhone sends it first.
    func sends(_ song: Song, to mac: MacInfo) -> Bool { link?.libraryEntry(of: song, on: mac.id, hash: song.contentHash) == nil }

    /// Has the Mac separate `song`, after the question that says how long it takes.
    func run(_ song: Song, on mac: MacInfo) {
        guard let link, let model else { return }
        work?.cancel()
        let entry = link.libraryEntry(of: song, on: mac.id, hash: song.contentHash)
        var request = Request(macID: mac.id, songID: song.id, memoryKey: song.memoryKey, title: song.title, macSong: entry?.id,
                              hash: entry == nil ? song.contentHash : nil)
        SeparationActivity.shared.began()
        self.request = request
        phase = .separating(progress: 0, secondsLeft: nil)
        unreachable = false
        log.info("accurate: asking \(mac.name, privacy: .public) to separate \(song.title, privacy: .public)")
        work = Task { @MainActor [weak self] in
            do {
                var body: [String: Any] = ["name": song.title]
                var file: URL?
                if let entry {
                    body["song"] = entry.id
                } else {
                    file = model.fileOnPhone(of: song)
                    var hash = song.contentHash
                    if hash == nil, let file { hash = await Task.detached(priority: .userInitiated) { ContentHash.of(file) }.value }
                    guard let hash else { throw MacLink.Failure.notAMacSong }
                    request.hash = hash
                    self?.request = request
                    body["hash"] = hash
                }
                var answer = try await link.startAccurate(body, on: mac)
                if case .needsSong = answer {
                    guard let file, let hash = request.hash else { throw MacLink.Failure.notAMacSong }
                    self?.phase = .sending(0)
                    try await link.sendForAccurate(file, hash: hash, mac: mac) { value in
                        Task { @MainActor in if case .sending = self?.phase { self?.phase = .sending(value) } }
                    }
                    try Task.checkCancellation()
                    answer = try await link.startAccurate(body, on: mac)
                }
                guard let self, !Task.isCancelled, self.request?.songID == request.songID else { return }
                self.work = nil
                switch answer {
                case let .started(status):
                    self.take(status, from: mac)
                    if let job = status.job { self.apply(job, to: request, from: mac) }
                    self.poll()
                case let .busy(status):
                    self.take(status, from: mac)
                    let other = status.job?.name ?? mac.name
                    log.info("accurate: \(mac.name, privacy: .public) separates \(other, privacy: .public) already")
                    request.busyWith = other
                    self.request = request
                    self.phase = .busy(other)
                case .needsSong:
                    self.fail(request, "The Mac didn't accept the song")
                }
            } catch {
                guard let self, !Task.isCancelled, !(error is CancellationError), self.request?.songID == request.songID else { return }
                self.work = nil
                self.fail(request, error.localizedDescription)
            }
        }
    }

    /// Retry after a failure, or after the Mac was busy: from the player of the song, or from the songs face's pill
    /// while another song plays.
    func retry() {
        guard let request else { return }
        let playing = model?.player.song.flatMap { $0.id == request.songID || $0.memoryKey == request.memoryKey ? $0 : nil }
        guard let song = playing ?? requestSong, let mac = link?.macs.first(where: { $0.id == request.macID }) ?? mac(for: song) else { return }
        run(song, on: mac)
    }

    /// Resume Accurate Stem Separation: the Mac goes on from the last window that it finished. The task ends once the
    /// Mac answered, which the Resume button of the Live Activity waits for.
    @discardableResult
    func resume() -> Task<Void, Never>? {
        guard var request, request.paused == true, let link, let mac = link.macs.first(where: { $0.id == request.macID }) else { return nil }
        log.info("accurate: resuming \(request.title, privacy: .public) on \(mac.name, privacy: .public)")
        request.paused = nil
        self.request = request
        phase = .separating(progress: request.progress, secondsLeft: nil)
        return Task { @MainActor [weak self] in
            do {
                try await link.resumeAccurate(on: mac)
            } catch {
                log.error("accurate: \(mac.name, privacy: .public) didn't resume: \(error.localizedDescription, privacy: .public)")
            }
            guard let self, let request = self.request else { return }
            await self.check(request)
            self.poll()
        }
    }

    /// Stop Accurate Stem Separation: the Mac stops and throws its progress away. The task ends once the Mac answered,
    /// which the Stop button of the Live Activity waits for, since iOS may suspend the app right after it.
    @discardableResult
    func stop() -> Task<Void, Never>? {
        guard let request, let link, let mac = link.macs.first(where: { $0.id == request.macID }) else { return nil }
        log.info("accurate: stopping \(request.title, privacy: .public) on \(mac.name, privacy: .public)")
        let sending: Bool = if case .sending = phase { true } else { false }
        work?.cancel()
        work = nil
        SeparationActivity.shared.finish(done: false)
        self.request = nil
        phase = nil
        // A song that is still being sent never started on the Mac.
        guard !sending else { return nil }
        return Task { @MainActor [weak self] in
            do {
                try await link.cancelAccurate(on: mac)
            } catch {
                log.error("accurate: \(mac.name, privacy: .public) didn't stop: \(error.localizedDescription, privacy: .public)")
            }
            if let status = try? await link.accurate(on: mac) { self?.take(status, from: mac) }
        }
    }

    /// Dismiss, after a failure or a busy Mac: the songs face's pill goes away until the next separation.
    func dismiss() {
        guard let request, request.failure != nil || request.busyWith != nil else { return }
        self.request = nil
        phase = nil
    }

    private func fail(_ request: Request, _ message: String) {
        log.error("accurate: \(request.title, privacy: .public) failed: \(message, privacy: .public)")
        var failed = request
        failed.failure = message
        self.request = failed
        phase = .failed(message)
    }

    // MARK: Asking the Mac

    /// Asks the Mac every few seconds how the separation goes while the app is in front, and every 30 seconds while it
    /// runs in the background (as it does while a song plays), until its stems are here, it fails or it is stopped.
    func poll() {
        guard poller == nil, let request, request.failure == nil, request.busyWith == nil else { return }
        poller = Task { @MainActor [weak self] in
            var lastAsked = Date.distantPast
            while let self, let request = self.request, request.failure == nil, request.busyWith == nil, !Task.isCancelled {
                let active = UIApplication.shared.applicationState == .active
                if self.work == nil, active || Date().timeIntervalSince(lastAsked) >= 30 {
                    lastAsked = Date()
                    await self.check(request)
                }
                try? await Task.sleep(for: .seconds(self.unreachable ? 6 : 4))
            }
            self?.poller = nil
        }
    }

    /// The background refresh that iOS gives the app: the Mac is asked once, and stems that are done are downloaded.
    /// True when the Mac answered.
    func checkInBackground() async -> Bool {
        guard let request, request.failure == nil, request.busyWith == nil, work == nil else { return false }
        await check(request)
        if let work { await work.value }
        return !unreachable
    }

    /// A separation waits for its stems, which the background refresh asks about.
    var waitsForMac: Bool { request.map { $0.failure == nil && $0.busyWith == nil } ?? false }

    private func check(_ request: Request) async {
        guard let link else { return }
        guard let mac = link.macs.first(where: { $0.id == request.macID }) else {
            // The Mac was forgotten: nothing is left to ask.
            self.request = nil
            phase = nil
            return
        }
        do {
            let status = try await link.accurate(on: mac)
            unreachable = false
            take(status, from: mac)
            guard self.request == request, work == nil else { return }
            guard let job = status.job, matches(job, request) else {
                // The Mac moved on to another job or has none: the stems of a finished one are asked for.
                return download(request, from: mac, missing: "The Mac stopped the separation")
            }
            apply(job, to: request, from: mac)
        } catch {
            guard self.request == request else { return }
            if MacLink.dropped(error) {
                if !unreachable { log.info("accurate: \(mac.name, privacy: .public) doesn't answer") }
                unreachable = true
            } else {
                log.error("accurate: \(mac.name, privacy: .public) answered \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func apply(_ job: MacWire.AccurateJob, to request: Request, from mac: MacInfo) {
        var request = request
        switch job.phase {
        case .running:
            phase = .separating(progress: job.progress, secondsLeft: job.secondsLeft)
            request.paused = nil
        case .waiting:
            phase = .waiting(progress: job.progress)
            request.paused = nil
        case .model:
            phase = .model(job.progress)
            request.paused = nil
        case .paused:
            if phase != .paused(progress: job.progress) { log.info("accurate: \(request.title, privacy: .public) paused on \(mac.name, privacy: .public)") }
            phase = .paused(progress: job.progress)
            request.paused = true
        case .done:
            return download(request, from: mac, missing: "The Mac has no stems for the song")
        case .failed:
            return fail(request, job.error ?? "The Mac couldn't separate the song")
        case .stopped:
            log.info("accurate: \(request.title, privacy: .public) was stopped on \(mac.name, privacy: .public)")
            SeparationActivity.shared.finish(done: false)
            self.request = nil
            phase = nil
            return
        }
        request.progress = job.progress
        request.secondsLeft = job.secondsLeft
        self.request = request
    }

    /// Downloads the stems that the Mac separated and keeps them for the song, which then plays them. `missing` is the
    /// failure when the Mac has none for the song.
    private func download(_ request: Request, from mac: MacInfo, missing: String) {
        guard work == nil, let link else { return }
        var query: [URLQueryItem] = []
        if let id = request.macSong { query.append(URLQueryItem(name: "song", value: id)) } else if let hash = request.hash {
            query.append(URLQueryItem(name: "hash", value: hash))
        }
        guard !query.isEmpty else { return fail(request, missing) }
        let target = StemsCacheFile.accurateURL(key: request.memoryKey)
        let folder = target.deletingLastPathComponent()
        let download = folder.appendingPathComponent("\(UUID().uuidString).download")
        phase = .downloading(0)
        let began = Date()
        work = Task { @MainActor [weak self] in
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try await link.downloadAccurate(query, from: mac, to: download) { value in
                    Task { @MainActor in if case .downloading = self?.phase { self?.phase = .downloading(value) } }
                }
                // Stems that can't be opened would never play: the download is thrown away and counts as failed.
                let held = try StemsCacheFile(opening: download).held
                try? FileManager.default.removeItem(at: target)
                try FileManager.default.moveItem(at: download, to: target)
                log.info("accurate: \(held.count) stems of \(request.title, privacy: .public) downloaded in \(Date().timeIntervalSince(began), format: .fixed(precision: 1)) s")
                guard let self else { return }
                self.work = nil
                if self.request?.songID == request.songID {
                    SeparationActivity.shared.finish(done: true)
                    self.request = nil
                    self.phase = nil
                }
                self.model?.accurateStemsArrived(key: request.memoryKey)
            } catch {
                try? FileManager.default.removeItem(at: download)
                guard let self, !Task.isCancelled, !(error is CancellationError) else { return }
                self.work = nil
                guard self.request?.songID == request.songID else { return }
                if case MacTransfer.Failure.status(404, _) = error {
                    self.fail(request, missing)
                } else if MacLink.dropped(error) {
                    // The next poll finds the job done again and downloads it once the Mac answers.
                    self.unreachable = true
                    self.phase = .separating(progress: 1, secondsLeft: nil)
                } else {
                    self.fail(request, error.localizedDescription)
                }
            }
        }
    }
}

/// Times in words for the accurate separation: "18 minutes", "1 hour 10 minutes".
enum AccurateTime {
    static func words(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int((seconds / 60).rounded()))
        func count(_ n: Int, _ unit: String) -> String { n == 1 ? "1 \(unit)" : "\(n) \(unit)s" }
        guard minutes >= 60 else { return count(minutes, "minute") }
        let hours = count(minutes / 60, "hour")
        return minutes % 60 == 0 ? hours : "\(hours) \(count(minutes % 60, "minute"))"
    }
}

extension AppModel {
    /// The stems of the Mac's accurate separation, kept on the iPhone for the song, while their file is there.
    func accurateStems(of song: Song) -> URL? {
        let url = StemsCacheFile.accurateURL(key: song.memoryKey)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Plays the song's accurate stems when the iPhone has them, in place of the live stems. True when it does.
    @discardableResult
    func useAccurateStems(for song: Song, on player: Player) -> Bool {
        guard !player.streaming, player.song?.id == song.id, let url = accurateStems(of: song) else { return false }
        if player.engine.accurateStems != nil { return true }
        guard player.engine.useAccurateStems(at: url) else {
            // Stems of another version of the song, which can't play with it.
            log.error("accurate: the stems of \(song.title, privacy: .public) don't fit the song, removing them")
            try? FileManager.default.removeItem(at: url)
            return false
        }
        return true
    }

    /// The accurate stems of a song arrived: the song that plays on the iPhone takes them at once.
    func accurateStemsArrived(key: String) {
        guard let song = player.song, song.memoryKey == key else { return }
        stopMacStems()
        player.setMacStems(nil)
        if useAccurateStems(for: song, on: player) { player.refresh() }
    }
}
