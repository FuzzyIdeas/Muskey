import Foundation
import Network
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "TVServer")

/// Advertises Muskey on this TV to iPhones and iPads on the network (TVHandoff), and takes the commands of the one that
/// connected last. Each connection gets a report of what plays every second, and at once after each change.
@MainActor
final class TVServer {
    private let player: TVPlayer
    private var listener: NWListener?
    private var channel: TVChannel?
    private var ticker: Timer?
    private var restarts = 0

    init(player: TVPlayer) {
        self.player = player
        player.onChange = { [weak self] in self?.report() }
        // Next, Previous and Shuffle on the Siri Remote go to the iPhone, which hands the song over as usual.
        player.onRequest = { [weak self] request in
            guard let channel = self?.channel, channel.phase == .ready else { return }
            channel.send(TVHandoff.Message(request: request))
        }
        // A song chosen on the back of the record while an iPhone plays the songs plays from the iPhone's list.
        player.onPick = { [weak self] id in
            guard let channel = self?.channel, channel.phase == .ready else { return }
            channel.send(TVHandoff.Message(pick: id))
        }
        player.onLyricsMove = { [weak self] move in
            guard let channel = self?.channel, channel.phase == .ready else { return }
            channel.send(TVHandoff.Message(lyricsMove: move))
        }
    }

    func start() {
        guard listener == nil else { return }
        do {
            let listener = try NWListener(using: .tcp)
            // No name: Bonjour takes the TV's name, which is the name that the Mac lists the TV under.
            listener.service = NWListener.Service(type: TVHandoff.serviceType)
            listener.stateUpdateHandler = { [weak self] state in
                MainActor.assumeIsolated { self?.changed(state) }
            }
            listener.serviceRegistrationUpdateHandler = { [weak self] change in
                guard case let .add(endpoint) = change, case let .service(name, _, _, _) = endpoint else { return }
                MainActor.assumeIsolated { self?.player.library?.tvName = name }
            }
            listener.newConnectionHandler = { [weak self] connection in
                MainActor.assumeIsolated { self?.accept(connection) }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            log.error("listener: \(error.localizedDescription, privacy: .public)")
        }
        if ticker == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { _ in
                MainActor.assumeIsolated { [weak self] in self?.report() }
            }
            timer.tolerance = 0.1
            RunLoop.main.add(timer, forMode: .common)
            ticker = timer
        }
    }

    private func changed(_ state: NWListener.State) {
        switch state {
        case .ready:
            restarts = 0
            log.notice("advertising \(TVHandoff.serviceType, privacy: .public) on port \(self.listener?.port?.rawValue ?? 0)")
        case let .failed(error):
            log.error("listener failed: \(error.localizedDescription, privacy: .public)")
            listener?.cancel()
            listener = nil
            // A network change can end the listener; it starts again a few times, a little later each time.
            guard restarts < 5 else { return }
            restarts += 1
            let delay = Double(restarts) * 2
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                self?.start()
            }
        default:
            break
        }
    }

    /// The iPhone that connected last is the remote: an earlier connection is closed.
    private func accept(_ connection: NWConnection) {
        if let old = channel {
            old.onClose = nil
            old.close()
        }
        let channel = TVChannel(connection)
        channel.onMessage = { [weak self, weak channel] message in
            guard let self, let channel, self.channel === channel else { return }
            handle(message)
        }
        channel.onClose = { [weak self, weak channel] in
            guard let self, self.channel === channel else { return }
            self.channel = nil
            player.phoneLeft()
        }
        self.channel = channel
        channel.start()
        player.phoneCame()
        log.notice("iPhone connected")
    }

    private func handle(_ message: TVHandoff.Message) {
        guard message.version <= TVHandoff.version else { return }
        if let play = message.play {
            player.play(play)
        } else if let control = message.control {
            player.control(control, seconds: message.seconds)
        } else if message.hello == true {
            report()
        }
        if let changes = message.changes { player.apply(changes) }
        if let level = message.level { player.apply(level) }
        if message.retryStems == true { player.retryStems() }
        if let lyrics = message.lyrics { player.showLyrics(lyrics) }
        if let locks = message.locks { player.adoptLocks(locks) }
        if let queue = message.queue { player.take(queue) }
    }

    private func report() {
        guard let channel, channel.phase == .ready else { return }
        channel.send(TVHandoff.Message(report: player.report))
    }
}
