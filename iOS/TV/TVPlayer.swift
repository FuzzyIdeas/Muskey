import AVFoundation
import MediaPlayer
import Observation
import os
import UIKit

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "TVPlayer")

/// Plays the song that an iPhone handed over, from the Mac that has it, with AVPlayer: the TV's speakers, AirPlay and
/// the Siri Remote all work with it as with any other player of the TV.
@MainActor @Observable
final class TVPlayer {
    enum Phase: Equatable {
        case waiting
        /// Asking the Mac's addresses which one answers.
        case connecting
        case loading
        case ready
        case failed(TVHandoff.Failure)
    }

    private(set) var phase = Phase.waiting
    private(set) var song: TVHandoff.Song?
    private(set) var cover: UIImage?
    private(set) var macName: String?
    private(set) var playing = false
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    private(set) var ended = false
    /// The tempo that the song plays at, 1 for its own.
    private(set) var speed: Double = 1
    /// The song is meant to be heard, also while it loads, until a pause from the iPhone or the TV.
    private var wantsPlaying = false
    var paused: Bool { !wantsPlaying }

    /// Called after each change that the iPhone should hear about at once.
    @ObservationIgnored var onChange: (() -> Void)?

    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private let macs = TVMacs()
    @ObservationIgnored private var load: Task<Void, Never>?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var statusObserver: NSKeyValueObservation?

    init() {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        } catch {
            log.error("audio session: \(error.localizedDescription, privacy: .public)")
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.ticked(time) }
        }
        // KVO on AVPlayer can arrive on another thread.
        statusObserver = player.observe(\.timeControlStatus) { [weak self] _, _ in
            Task { @MainActor in self?.statusChanged() }
        }
        setUpRemoteCommands()
        if Self.mocked { startMock() }
    }

    // MARK: Commands from the iPhone

    func play(_ request: TVHandoff.Play) {
        load?.cancel()
        macs.keep(request.mac)
        song = request.song
        cover = request.song.cover.flatMap(UIImage.init(data:))
        macName = request.mac.name
        duration = request.song.duration
        position = max(0, request.position)
        wantsPlaying = request.playing
        playing = false
        ended = false
        phase = .connecting
        player.pause()
        player.replaceCurrentItem(with: nil)
        updateNowPlaying()
        changed()
        load = Task { [weak self] in await self?.open(request) }
    }

    func control(_ control: TVHandoff.Control, seconds: Double? = nil) {
        switch control {
        case .play:
            wantsPlaying = true
            if ended {
                ended = false
                position = 0
                if phase == .ready { player.seek(to: .zero) }
            }
            if phase == .ready { player.play() }
        case .pause:
            wantsPlaying = false
            player.pause()
        case .seek:
            guard let seconds else { return }
            position = max(0, duration > 0 ? min(seconds, duration) : seconds)
            ended = false
            if phase == .ready {
                player.seek(to: CMTime(seconds: position, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            }
        case .stop:
            stop()
            return
        }
        updateNowPlaying()
        changed()
    }

    func togglePlay() {
        if Self.mocked {
            wantsPlaying.toggle()
            playing = wantsPlaying
            return
        }
        control(wantsPlaying && !ended ? .pause : .play)
    }

    /// Back to waiting for an iPhone.
    func stop() {
        load?.cancel()
        load = nil
        wantsPlaying = false
        player.pause()
        player.replaceCurrentItem(with: nil)
        song = nil
        cover = nil
        playing = false
        ended = false
        position = 0
        duration = 0
        phase = .waiting
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        changed()
    }

    var report: TVHandoff.Report {
        var failure: TVHandoff.Failure?
        if case let .failed(reason) = phase { failure = reason }
        return TVHandoff.Report(entry: song?.entry, playing: playing, position: currentPosition, duration: duration > 0 ? duration : nil,
                                loading: phase == .connecting || phase == .loading, ended: ended, failure: failure)
    }

    /// The player's own time while the song is open, which is fresher than the last tick.
    private var currentPosition: Double {
        guard phase == .ready, !ended else { return position }
        let seconds = player.currentTime().seconds
        return seconds.isFinite ? max(0, seconds) : position
    }

    // MARK: Loading

    private func open(_ request: TVHandoff.Play) async {
        guard let route = await macs.route(for: request.mac, hint: request.base) else {
            if !Task.isCancelled { fail(.macUnreachable) }
            return
        }
        guard !Task.isCancelled else { return }
        phase = .loading
        changed()
        let url = Self.fileURL(route.base, entry: request.song.entry)
        if await start(AVURLAsset(url: url, options: Self.streamOptions(url, key: request.mac.key))) { return }
        guard !Task.isCancelled else { return }
        // AVFoundation didn't open the stream, so the file comes over whole and plays from the TV.
        log.notice("stream didn't open, downloading \(request.song.entry, privacy: .public)")
        guard let file = await download(url, key: request.mac.key, ext: request.song.ext) else {
            guard !Task.isCancelled else { return }
            macs.forgetRoute(of: request.mac)
            fail(.macUnreachable)
            return
        }
        guard !Task.isCancelled else { return }
        if await start(AVURLAsset(url: file)) { return }
        if !Task.isCancelled { fail(.unplayable) }
    }

    /// Opens the asset in the player at the moment that the iPhone asked for, and plays it when the iPhone wants it
    /// heard. False when the asset didn't open within 20 seconds.
    private func start(_ asset: AVURLAsset) async -> Bool {
        let item = AVPlayerItem(asset: asset)
        player.replaceCurrentItem(with: item)
        watchEnd(of: item)
        let deadline = Date().addingTimeInterval(20)
        while item.status == .unknown, Date() < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard item.status == .readyToPlay, !Task.isCancelled else {
            if let error = item.error { log.error("item failed: \(error.localizedDescription, privacy: .public)") }
            return false
        }
        if position > 0.5 {
            await player.seek(to: CMTime(seconds: position, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        guard !Task.isCancelled else { return true }
        let seconds = item.duration.seconds
        if seconds.isFinite, seconds > 0 { duration = seconds }
        phase = .ready
        if wantsPlaying { player.play() }
        updateNowPlaying()
        changed()
        return true
    }

    private func fail(_ failure: TVHandoff.Failure) {
        log.error("failed: \(failure.rawValue, privacy: .public)")
        player.replaceCurrentItem(with: nil)
        playing = false
        phase = .failed(failure)
        changed()
    }

    static func fileURL(_ base: URL, entry: String) -> URL {
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        components.path = "/api/file"
        components.queryItems = [URLQueryItem(name: "song", value: entry)]
        // URLComponents leaves + as it is, and the Mac reads it as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url!
    }

    /// The pairing key goes in the cookie that the Mac's web remote reads, since AVFoundation has no public option for
    /// the header that the iPhone sends it in.
    static func streamOptions(_ url: URL, key: String) -> [String: Any] {
        guard let host = url.host,
              let cookie = HTTPCookie(properties: [.name: "muskey", .value: key, .domain: host, .path: "/", .originURL: url])
        else { return [:] }
        return [AVURLAssetHTTPCookiesKey: [cookie]]
    }

    /// Downloads the song into the caches, in place of the one downloaded before, since the TV keeps little space.
    private func download(_ url: URL, key: String, ext: String?) async -> URL? {
        let fm = FileManager.default
        let folder = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Songs", isDirectory: true)
        try? fm.removeItem(at: folder)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent("song." + (ext?.isEmpty == false ? ext! : "m4a"))
        var request = URLRequest(url: url)
        request.setValue(key, forHTTPHeaderField: MacReach.keyHeader)
        request.timeoutInterval = 30
        do {
            let (temporary, response) = try await URLSession.shared.download(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            try fm.moveItem(at: temporary, to: target)
            return target
        } catch {
            log.error("download failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    // MARK: Player events

    private func watchEnd(of item: AVPlayerItem) {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reachedEnd() }
        }
    }

    private func reachedEnd() {
        ended = true
        wantsPlaying = false
        playing = false
        if duration > 0 { position = duration }
        updateNowPlaying()
        changed()
    }

    private func ticked(_ time: CMTime) {
        guard phase == .ready, !ended, time.seconds.isFinite else { return }
        position = max(0, time.seconds)
    }

    private func statusChanged() {
        let now = player.timeControlStatus == .playing
        guard now != playing else { return }
        playing = now
        // A pause from the Siri Remote or Control Center is the TV's own, and the iPhone hears of it in the report.
        if player.timeControlStatus == .paused, phase == .ready, !ended { wantsPlaying = false }
        updateNowPlaying()
        changed()
    }

    private func changed() { onChange?() }

    // MARK: Mock

    /// `--mock-now-playing` shows Now Playing with a song named Night Ferry whose time moves, without an iPhone or a
    /// Mac, for screenshots in the simulator. Play/Pause on the remote pauses it.
    static let mocked = ProcessInfo.processInfo.arguments.contains("--mock-now-playing")
    @ObservationIgnored private var mockClock: Timer?

    private func startMock() {
        song = TVHandoff.Song(entry: "mock", title: "Night Ferry", artist: "Fen Ashby", album: "Harbour Lights", duration: 241, ext: "m4a")
        cover = Self.mockCover()
        macName = "MacBook Pro"
        duration = 241
        position = 63
        wantsPlaying = true
        playing = true
        phase = .ready
        let timer = Timer(timeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated { [weak self] in
                guard let self, playing else { return }
                position = position + 0.5 > duration ? 0 : position + 0.5
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        mockClock = timer
    }

    /// A muted cover for the mock: dusk over a sea, with a low sun.
    private static func mockCover() -> UIImage {
        let side = 600.0
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
            let cg = context.cgContext
            let colors = [UIColor(red: 0.29, green: 0.32, blue: 0.38, alpha: 1).cgColor, UIColor(red: 0.62, green: 0.52, blue: 0.47, alpha: 1).cgColor]
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 1]) {
                cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: side * 0.62), options: [.drawsAfterEndLocation])
            }
            UIColor(red: 0.86, green: 0.74, blue: 0.6, alpha: 1).setFill()
            cg.fillEllipse(in: CGRect(x: side * 0.36, y: side * 0.4, width: side * 0.28, height: side * 0.28))
            UIColor(red: 0.18, green: 0.22, blue: 0.27, alpha: 1).setFill()
            cg.fill(CGRect(x: 0, y: side * 0.62, width: side, height: side * 0.38))
        }
    }

    // MARK: Now Playing

    private func setUpRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.control(.play) }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.control(.pause) }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.togglePlay() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            MainActor.assumeIsolated { self?.control(.seek, seconds: event.positionTime) }
            return .success
        }
    }

    private func updateNowPlaying() {
        guard let song else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.title,
            MPMediaItemPropertyArtist: song.artist,
            MPMediaItemPropertyAlbumTitle: song.album,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentPosition,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
        ]
        if let cover {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: cover.size) { _ in cover }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
