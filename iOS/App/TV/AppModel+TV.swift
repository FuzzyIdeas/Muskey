import Foundation
import UIKit

/// The moment that a song continues from on the TV, or on the iPhone after the TV, when the output moves.
struct TVResume: Equatable {
    var songID: String
    var time: TimeInterval
    var playing: Bool
}

/// Songs on an Apple TV, with the iPhone as the remote (TVOutput.swift). While the output is the TV, every song that a
/// Mac has opens on the TV instead of the iPhone or the Mac, and the player face follows the TV's reports as it
/// follows a Mac that plays the song. The key, the tempo, the loop and the instruments change on the TV, which plays
/// the song through the iPhone's engine, and the Mac that has the song separates its instruments for the TV.
extension AppModel {
    /// The Mac that has the song, and the Mac's own entry of it: the song's Mac, or for a song of the Muskey folder the
    /// current Mac when it lists the same file.
    func tvSource(for song: Song) async -> (mac: MacInfo, entry: MacWire.LibrarySong)? {
        guard let macLink else { return nil }
        switch song.source {
        case .mac:
            guard let mac = macLink.mac(id: song.macID), let entry = await macLink.entry(of: song) else { return nil }
            return (mac, entry)
        case .local:
            guard let mac = macLink.current, let entry = macLink.libraryEntry(of: song, on: mac.id, hash: nil) else { return nil }
            return (mac, entry)
        case .macStream:
            return nil
        }
    }

    /// The Output menu offers the TVs for the song: a song of a Mac's folders, or one of the Muskey folder that the
    /// current Mac has too. A song of another app plays only on its Mac. A TV that isn't paired is offered too, and
    /// leads to pairing.
    func canPlayOnTV(_ song: Song) -> Bool {
        guard !tvOutput.all.isEmpty else { return false }
        guard let macLink else { return tvOutput.mocked && song.macID != nil }
        switch song.source {
        case .mac: return true
        case .local: return macLink.current.map { macLink.libraryEntry(of: song, on: $0.id, hash: nil) != nil } ?? false
        case .macStream: return false
        }
    }

    /// Hands the song to the TV: the Mac opens Muskey there when the TV isn't connected, and the iPhone stops playing.
    func openOnTV(_ song: Song, on player: Player) async throws {
        endMacStream()
        player.engine.pause()
        player.setStreaming(false)
        guard let macLink, let tv = tvOutput.current else { throw TVOutput.Failure.notFound(String(localized: "TV")) }
        guard let source = await tvSource(for: song) else {
            // The song before it stops on the TV, since the player face moved on.
            tvOutput.send(.pause)
            throw TVOutput.Failure.notOnMac(macLink.current?.name ?? String(localized: "Mac"))
        }
        let resume = tvResume?.songID == song.id ? tvResume : nil
        tvResume = nil
        if !tvOutput.connected(to: tv) {
            let pill = String(localized: "Connecting to \(tv.name)")
            tvPill = pill
            player.setActivity(.init(title: pill, progress: nil))
        }
        let ext = (source.entry.path as NSString).pathExtension
        let handed = TVHandoff.Song(entry: source.entry.id, title: song.title, artist: song.artist, album: song.album,
                                    duration: song.duration > 0 ? song.duration : source.entry.duration, ext: ext.isEmpty ? nil : ext,
                                    cover: await tvCover(for: song), key: song.key.flatMap(MusicKey.init),
                                    bpm: song.bpm.flatMap { $0 > 0 ? $0 : nil })
        do {
            try await tvOutput.play(handed, id: song.id, mac: source.mac, base: macLink.answers(source.mac)?.base, position: resume?.time ?? 0,
                                    playing: resume?.playing ?? true, changes: tvChanges(of: player), level: player.tvLevel(of: song),
                                    on: tv, macLink: macLink)
        } catch {
            // Retry starts the song on the TV from the same moment.
            if let resume { tvResume = resume }
            tvPill = nil
            throw error
        }
        guard player.song?.id == song.id else { return }
        player.setStreaming(true)
        player.streamOutput = .tv
        player.setDuration(handed.duration)
        fetchLyrics(song, audio: nil)
    }

    /// The cover as a JPEG for the TV, at most `TVHandoff.coverSide` pixels on its longest side.
    private func tvCover(for song: Song) async -> Data? {
        // The song doesn't wait for a cover that a busy Mac takes long to send. The load goes on for the player face.
        let artwork = artwork
        let image = await withCheckedContinuation { (continuation: CheckedContinuation<UIImage?, Never>) in
            var waiting: CheckedContinuation<UIImage?, Never>? = continuation
            func finish(_ image: UIImage?) {
                waiting?.resume(returning: image)
                waiting = nil
            }
            Task { @MainActor in finish(await artwork.image(for: song) ?? artwork.cachedThumbnail(song)) }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.5))
                finish(artwork.cachedThumbnail(song))
            }
        }
        guard let image else { return nil }
        let width = image.size.width * image.scale, height = image.size.height * image.scale
        guard width > 0, height > 0 else { return nil }
        let scale = min(1, TVHandoff.coverSide / max(width, height))
        let size = CGSize(width: (width * scale).rounded(), height: (height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.85) { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    /// A command of the player face for the song on the TV. A play while the TV isn't connected hands the song over
    /// again, as Retry does.
    func sendToTV(_ command: RemoteCommand) {
        switch command {
        case .play:
            if player.activity?.failed == true {
                Task { await player.retry() }
                return
            }
            tvOutput.send(.play)
        case .pause:
            tvOutput.send(.pause)
        case .fromTheStart:
            tvOutput.send(.seek, seconds: 0)
            tvOutput.send(.play)
        case let .seek(seconds):
            tvOutput.send(.seek, seconds: max(0, seconds))
        case .semitones, .speed, .volumes, .loop:
            // The player changed already: the TV gets all of its changes at once.
            tvOutput.sendChanges(tvChanges(of: player))
        }
        player.refresh()
    }

    /// The key, the tempo, the loop and the instruments of the player, as the TV plays them.
    func tvChanges(of player: Player) -> TVHandoff.Changes {
        TVHandoff.Changes(semitones: player.semitones, speed: player.speed, loop: player.loop.map { [$0.lowerBound, $0.upperBound] },
                          volumes: Stem.allCases.map { player.volumes[$0] ?? 1 })
    }

    /// The lyrics show on the TV while the iPhone shows them for the song that the TV plays, as large lines that scroll
    /// with the song.
    func tvLyricsChanged() {
        // Lyrics that arrive for the next song before it is handed over wait for its play.
        guard player.streaming, player.streamOutput == .tv, let entry = tvOutput.source?.entry, tvOutput.title == player.song?.title
        else { return }
        var lines: [LyricLine] = []
        var estimated = false
        if discFace == .lyrics, case let .ready(ready, _, guessed) = lyrics {
            lines = ready
            estimated = guessed
        }
        tvOutput.sendLyrics(TVHandoff.Lyrics(entry: entry, lines: lines, estimated: estimated, shift: lines.isEmpty ? nil : lyricsTiming?.shift,
                                             shiftAt: lines.isEmpty ? nil : lyricsTiming?.at))
    }

    /// The Siri Remote moved the lines of the lyrics: the iPhone keeps the shift too, and sends the lines moved.
    func tvMovedLyrics(_ move: TVHandoff.LyricsMove) {
        guard let song = player.song else { return }
        let timing = LyricsTiming(shift: LyricsShift.clamped(move.shift), mark: move.mark, at: move.at ?? Date().timeIntervalSince1970)
        LyricsShift.keep(timing, for: song.memoryKey, pending: move.at == nil)
        refreshLyricsShift()
        shareLyricsTiming(of: song, after: .seconds(1.5))
    }

    /// Next, Previous or Shuffle on the Siri Remote of the TV that plays the song. The TV restarts the song by itself
    /// for a Previous after its first seconds.
    func tvRequested(_ request: TVHandoff.Request) {
        guard player.streaming, player.streamOutput == .tv else { return }
        switch request {
        case .next: Task { await player.next() }
        case .previous: Task { await player.previous() }
        // Shuffle plays the first song of the new order at once, as CarPlay's Shuffle does.
        case .shuffle: if player.reshuffle() { Task { await player.next() } }
        case .inOrder: player.playInOrder()
        }
    }

    /// A song of the iPhone's list, chosen on the back of the TV's record: it plays in the same list, which keeps its
    /// order, shuffled or not.
    func tvPicked(_ id: String) {
        guard player.streaming, player.streamOutput == .tv, player.song?.id != id else { return }
        let list = player.context == .queue ? library.queue : player.contextSongs
        guard let song = list.first(where: { $0.id == id }) else { return }
        Task { await player.play(song, context: player.context) }
    }

    /// The songs that the Siri Remote of the TV can go to, whether Shuffle shuffled them, and the songs of the list
    /// around the one that plays, which the TV shows at the edges of its screen and on the back of its record.
    var tvQueue: TVHandoff.Queue {
        var queue = TVHandoff.Queue(hasPrevious: player.hasPrevious, hasNext: player.hasNext, canShuffle: player.canShuffle,
                                    shuffled: player.isShuffled)
        guard let song = player.song else { return queue }
        let list = (player.context == .queue ? [song] + library.queue.filter { $0.id != song.id } : player.contextSongs)
            .filter { $0.id == song.id || canPlay($0) }
        guard let index = list.firstIndex(where: { $0.id == song.id }) else { return queue }
        let window = max(0, index - Self.tvListReach) ..< min(list.count, index + Self.tvListReach + 1)
        queue.songs = list[window].map { song in
            var mac: (id: String, song: String)?
            if case let .mac(macID, songID) = song.source { mac = (macID, songID) }
            return TVHandoff.Listed(id: song.id, title: song.title, artist: song.artist, album: song.album, duration: song.duration,
                                    trackNumber: song.trackNumber, macID: mac?.id, macSong: mac?.song)
        }
        queue.index = index - window.lowerBound
        if let entry = tvOutput.source?.entry, tvOutput.songID == song.id {
            queue.entry = entry
            queue.next = tvFollowing(song)
            queue.repeats = player.repeatSong
        }
        switch player.context {
        case let .album(id):
            if let album = library.album(id: id) {
                queue.title = album.title
                queue.artist = album.artist
            }
        case let .artist(name): queue.title = name
        case .queue: queue.title = String(localized: "Queue")
        case let .preset(id): queue.title = presets[id]?.name ?? ""
        default: break
        }
        return queue
    }

    /// The songs after this one that a Mac has, for the TV to play while the iPhone is locked. They are looked up again only
    /// when the songs change.
    private func tvFollowing(_ song: Song) -> [TVHandoff.Following] {
        let songs = Array(player.upNext.prefix(Self.tvFollowingReach))
        let ids = [song.id] + songs.map(\.id)
        if tvOutput.following.ids == ids { return tvOutput.following.songs }
        let entries = macLink?.libraryEntries(of: songs) ?? [:]
        let playing = tvOutput.source?.mac.id
        let following = songs.compactMap { song -> TVHandoff.Following? in
            guard let (mac, entry) = entries[song.id] else { return nil }
            let ext = (entry.path as NSString).pathExtension
            let start = player.tvStart(of: song)
            return TVHandoff.Following(
                id: song.id,
                song: TVHandoff.Song(entry: entry.id, title: song.title, artist: song.artist, album: song.album,
                                     duration: song.duration > 0 ? song.duration : entry.duration, ext: ext.isEmpty ? nil : ext, cover: nil,
                                     key: song.key.flatMap(MusicKey.init), bpm: song.bpm.flatMap { $0 > 0 ? $0 : nil }),
                mac: mac.id == playing ? nil : mac, changes: start.changes, gain: start.gain
            )
        }
        tvOutput.following = (ids, following)
        return following
    }

    /// Several hours of songs, in a message of well under 100 KB.
    static let tvFollowingReach = 200

    /// The TV went on to a song of the list without the iPhone. False when the song isn't in the list anymore.
    func tvMovedOn(to id: String) -> Bool {
        // Also a song that can't play here now, as while the Mac hasn't answered since the iPhone woke up.
        guard player.streaming, player.streamOutput == .tv,
              let song = library.queue.first(where: { $0.id == id }) ?? player.contextSongs.first(where: { $0.id == id }) else { return false }
        tvResume = nil
        tvPill = nil
        if player.activity != nil { player.setActivity(nil) }
        lyrics = .loading
        player.followTV(song)
        fetchLyrics(song, audio: nil)
        return true
    }

    /// Muskey is in front again. iOS ends the connection to the TV while the iPhone is locked, and the TV plays on.
    func tvResumed() {
        guard player.streamOutput == .tv, let tv = tvOutput.current, !tvOutput.connected(to: tv), let song = player.song else { return }
        Task { @MainActor in
            // The first attempt can be one that started before the iPhone locked, whose time is over.
            for _ in 0 ..< 2 {
                guard player.song?.id == song.id, player.streamOutput == .tv else { return }
                if await tvOutput.reconnect(within: 6) {
                    tvResume = nil
                    if player.activity?.failed == true { player.setActivity(nil) }
                    return
                }
            }
        }
    }

    /// How many songs on each side of the one that plays the TV gets: a long playlist would make each message large.
    static let tvListReach = 100

    var tvLocks: TVHandoff.Locks {
        TVHandoff.Locks(key: player.keepKey, tempo: player.keepTempo, instruments: player.keepInstruments)
    }

    /// The Siri Remote changed the key, the tempo, the loop, the instruments or a lock on the TV: the player shows the
    /// same.
    func tvRemoteChanged(_ changes: TVHandoff.Changes, locks: TVHandoff.Locks?) {
        guard player.streaming, player.streamOutput == .tv else { return }
        player.adoptTV(changes, locks: locks)
    }

    /// The Vocals button's retry, after the TV's Mac didn't separate the instruments.
    func retryTVStems() {
        tvOutput.retryStems()
    }

    /// Picked in the Output menu: a TV, or another TV while one plays the song.
    func pickTV(_ tv: TVOutput.TV) {
        let before = tvOutput.current
        tvOutput.pick(tv)
        guard mac?.output == .tv else {
            mac?.output = .tv
            return
        }
        guard before?.id != tv.id, let song = player.song else { return }
        // The song moves from the TV that played it to the new one, at the same moment.
        tvResume = TVResume(songID: song.id, time: player.time, playing: player.isPlaying)
        tvOutput.stop()
        Task { await player.play(song, context: player.context) }
    }

    /// The output moved to the TV or away from it while a song is open: the song continues from the same moment where
    /// it is heard now.
    func tvOutputChanged(_ song: Song, from previous: MacOutput, to output: MacOutput) {
        if output == .tv {
            tvResume = TVResume(songID: song.id, time: player.time, playing: player.isPlaying || player.activity?.failed == true)
            Task { await player.play(song, context: player.context) }
            return
        }
        guard previous == .tv else { return }
        let at = player.time
        let playing = player.isPlaying
        tvOutput.stop()
        player.setStreaming(false)
        player.streamOutput = nil
        if player.activity != nil { player.setActivity(nil) }
        Task { @MainActor in
            await player.play(song, context: player.context)
            guard player.song?.id == song.id else { return }
            if at > 1 { player.seek(to: at) }
            if !playing { player.pause() }
        }
    }

    /// A report from the TV about the song that plays there.
    func tvReported(_ report: TVHandoff.Report) {
        guard player.streamOutput == .tv, let tv = tvOutput.current else { return }
        if let failure = report.failure {
            let macName = player.song.flatMap { mac?.mac(id: $0.macID)?.name } ?? mac?.current?.name ?? String(localized: "Mac")
            tvFailed(failure == .macUnreachable ? .macUnreachable(tv: tv.name, mac: macName) : .unplayable(tv.name))
            return
        }
        if !report.loading, let pill = tvPill, player.activity?.title == pill {
            tvPill = nil
            player.setActivity(nil)
        }
    }

    /// The connection to the TV ended. The iPhone may only have been in the background, so it connects again first,
    /// and the song stands still with a failure only when the TV doesn't answer.
    func tvClosed() {
        guard player.streamOutput == .tv, let song = player.song else { return }
        Task { @MainActor in
            if await tvOutput.reconnect(within: 6) { return }
            guard player.song?.id == song.id, player.streamOutput == .tv, let tv = tvOutput.current else { return }
            tvFailed(.unreachable(tv.name))
        }
    }

    /// The song stands still where it was, with the failure in the pill, and Retry hands it to the TV again from there.
    private func tvFailed(_ failure: TVOutput.Failure) {
        guard let song = player.song else { return }
        tvOutput.standStill()
        tvResume = TVResume(songID: song.id, time: player.time, playing: true)
        tvPill = nil
        player.setActivity(.init(title: failure.errorDescription ?? "", progress: nil, failed: true))
        player.refresh()
    }
}
