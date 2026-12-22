import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "TVRemote")

/// Looking up the lyrics on the Mac, after Lyrics was picked on the TV.
enum TVLyricsLookup: Equatable {
    case loading
    /// The Mac found no lyrics, or the song is instrumental.
    case unavailable
}

/// What the Siri Remote changes on Now Playing, without an iPhone: the key, the tempo, the instruments, the loop, the
/// locks, the lyrics and the song. Each change plays at once, as one from the iPhone does, and the report tells the
/// iPhone that drives the TV, which takes it into its player (`Report.remoteChanges`).
extension TVPlayer {
    // MARK: Key

    /// The song's key moved by the shift, nil for a song whose key isn't known.
    var heardKey: MusicKey? { song?.key?.transposed(changes.semitones) }

    /// Lock key shows once the key changed on a song whose key is known, and while it is on, as on the iPhone.
    var canKeepKey: Bool { locks.key || (changes.semitones != 0 && heardKey != nil) }

    /// An octave up or down at most, as on the iPhone.
    func setSemitones(_ value: Int) {
        let shift = max(-12, min(12, value))
        remoteChange { $0.semitones = shift }
        if locks.key, let heard = heardKey { keptKey = heard }
    }

    func toggleKeepKey() {
        locks.key.toggle()
        keptKey = locks.key ? heardKey : nil
        remoteChanged()
    }

    // MARK: Tempo

    /// From half the song's tempo to one and a half times it, in steps of 1%.
    func setSpeed(_ value: Double) {
        let speed = (max(0.5, min(1.5, value)) * 100).rounded() / 100
        remoteChange { $0.speed = speed }
    }

    /// Five BPM faster or slower than the tempo that plays, from a click up or down on Tempo in the row of controls, or
    /// 5% for a song whose tempo isn't known.
    func stepTempo(bpm direction: Int) {
        guard let bpm = song?.bpm, bpm > 0 else { return setSpeed(changes.speed + Double(direction) * 0.05) }
        let target = (bpm * changes.speed).rounded() + Double(5 * direction)
        let speed = max(0.5, min(1.5, target / bpm))
        remoteChange { $0.speed = (speed * 1000).rounded() / 1000 }
    }

    func toggleKeepTempo() {
        locks.tempo.toggle()
        remoteChanged()
    }

    // MARK: Instruments

    /// The instruments of the separation that the Mac does for the TV, in the order of the iPhone's row.
    var shownStems: [Stem] { Stem.displayOrder.filter(Stem.live.contains) }

    /// An instrument changed and still plays as it was, while the Mac separates the instruments.
    var instrumentsWaiting: Bool { separating != nil && changes.instrumentsChanged }

    func volume(of stem: Stem) -> Float { changes.volume(of: stem) }

    /// From 0 to 150%, with a catch at 100% on the way through, as the iPhone's slide has.
    func setVolume(_ volume: Float, of stem: Stem) {
        var next = (max(0, min(1.5, volume)) * 100).rounded() / 100
        if abs(next - 1) < 0.03 { next = 1 }
        remoteChange { $0.setVolume(next, of: stem) }
    }

    /// Mutes an instrument that plays, or plays one that is off. The last instrument that plays stays on, since every
    /// instrument muted plays nothing.
    func toggleMute(_ stem: Stem) {
        if volume(of: stem) < 0.01 {
            setVolume(1, of: stem)
        } else {
            guard shownStems.contains(where: { $0 != stem && volume(of: $0) > 0.01 }) else { return }
            setVolume(0, of: stem)
        }
    }

    var vocalsOff: Bool { volume(of: .vocals) < 0.01 }

    /// The Vocals button: the vocals off or on, and a retry after the instruments failed to separate.
    func toggleVocals() {
        if stemsFailed {
            retryStems()
            return
        }
        setVolume(vocalsOff ? 1 : 0, of: .vocals)
    }

    /// Plays that instrument alone, or every instrument again when it already plays alone.
    func solo(_ stem: Stem) {
        let alone = shownStems.allSatisfy { $0 == stem ? volume(of: $0) > 0.01 : volume(of: $0) < 0.01 }
        remoteChange { changes in
            for s in shownStems { changes.setVolume(alone ? 1 : (s == stem ? max(changes.volume(of: s), 1) : 0), of: s) }
        }
    }

    func playAllInstruments() {
        remoteChange { $0.volumes = [] }
    }

    func toggleKeepInstruments() {
        locks.instruments.toggle()
        remoteChanged()
    }

    // MARK: Loop

    /// Loop, as on the iPhone and as R on the Mac: starts a loop where the song is, ends it, then clears it.
    func pressLoop() {
        guard song != nil else { return }
        let position = heardTime
        if let start = loopStart {
            loopStart = nil
            let end = max(position, start + 0.25)
            remoteChange { $0.loop = [start, end] }
        } else if changes.loopRange != nil {
            remoteChange { $0.loop = nil }
        } else {
            loopStart = position
        }
    }

    // MARK: Songs

    // Next, Previous and Shuffle are with the queue in TVPlayer.swift (`songsAround`).

    // MARK: Locks from the iPhone

    /// The iPhone that drives the TV sent its locks, which differ from the TV's.
    func adoptLocks(_ locks: TVHandoff.Locks) {
        guard locks != self.locks else { return }
        if locks.key, !self.locks.key { keptKey = heardKey }
        if !locks.key { keptKey = nil }
        self.locks = locks
    }

    /// The changes that the locks carry to the next song that the TV starts by itself. A song from an iPhone comes with
    /// the iPhone's changes, since the iPhone keeps the same locks.
    func keptChanges(for next: TVHandoff.Song) -> TVHandoff.Changes {
        var kept = TVHandoff.Changes()
        if locks.key {
            if let heard = heardKey { keptKey = heard }
            if let from = next.key, let to = keptKey { kept.semitones = from.shift(to: to) }
        }
        if locks.tempo { kept.speed = changes.speed }
        if locks.instruments { kept.volumes = changes.volumes }
        return kept
    }

    // MARK: Lyrics

    /// Lyrics on the Siri Remote: the lyrics take the record's place, from the iPhone or from the Mac, and stay for the
    /// next songs until Lyrics is picked again.
    func toggleLyrics() {
        lyricsShown.toggle()
        if lyricsShown, lyrics == nil { findLyrics() } else if !lyricsShown { lyricsLookup = nil }
    }

    /// The lyrics of the song that plays are in the record's place.
    var showsLyrics: Bool { lyricsShown && lyrics != nil && lyrics?.entry == song?.entry }

    /// How far the lines are moved from their own times, in seconds.
    var lyricsShift: Double { lyrics?.shift ?? 0 }

    func moveLyrics(by seconds: Double) { setLyricsShift(lyricsShift + seconds) }

    /// Moves the lines, keeps the shift for the song, tells the iPhone that drives the TV, and has the Mac write it into
    /// the song's file, where every device finds it.
    func setLyricsShift(_ value: Double) {
        guard let lyrics else { return }
        let shift = LyricsShift.clamped(value)
        guard shift != lyricsShift else { return }
        let timing = LyricsTiming(shift: shift, mark: lyrics.mark)
        LyricsShift.keep(timing, for: lyrics.entry, pending: true)
        self.lyrics = lyrics.moved(to: shift)
        onLyricsMove?(TVHandoff.LyricsMove(entry: lyrics.entry, shift: shift, mark: timing.mark, at: timing.at))
        shareLyricsTiming(after: .seconds(1.5))
    }

    /// The newer of the timing kept on the TV and the one in the song's tags.
    private func lyricsTiming(of lyrics: TVHandoff.Lyrics) -> LyricsTiming? {
        LyricsTiming.newest(LyricsShift.kept(for: lyrics.entry), library?.lyricsTiming(of: lyrics.entry), mark: lyrics.mark)
    }

    /// Sends the Mac a timing that the song's file doesn't have yet, once the presses rest. One that the Mac couldn't take
    /// is sent when the song's lyrics show again.
    private func shareLyricsTiming(after delay: Duration = .zero) {
        guard let source, let entry = lyrics?.entry, LyricsShift.pending(for: entry) != nil else { return }
        lyricsShare?.cancel()
        lyricsShare = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, let timing = LyricsShift.pending(for: entry),
                  let route = await macs.route(for: source.mac, hint: source.base) else { return }
            var request = URLRequest(url: route.base.appending(path: "api/lyrics/timing"))
            request.httpMethod = "POST"
            request.setValue(source.mac.key, forHTTPHeaderField: MacReach.keyHeader)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONEncoder().encode(["song": entry, "timing": timing.text])
            guard let (_, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return }
            LyricsShift.written(timing, for: entry)
        }
    }

    /// Lyrics from the iPhone, with its shift, which the TV keeps. The iPhone gets the TV's when that one is newer.
    func lyricsFromPhone(_ lyrics: TVHandoff.Lyrics) -> TVHandoff.Lyrics {
        guard !lyrics.lines.isEmpty else { return lyrics }
        let theirs = lyrics.shift.map { LyricsTiming(shift: $0, mark: lyrics.mark, at: lyrics.shiftAt ?? Date().timeIntervalSince1970) }
        if let mine = lyricsTiming(of: lyrics), mine.at > theirs?.at ?? 0 {
            guard mine.shift != theirs?.shift else { return lyrics }
            onLyricsMove?(TVHandoff.LyricsMove(entry: lyrics.entry, shift: mine.shift, mark: mine.mark, at: mine.at))
            return lyrics.moved(to: mine.shift)
        }
        // The same timing may still wait for the Mac.
        if let theirs, theirs != LyricsShift.kept(for: lyrics.entry) { LyricsShift.keep(theirs, for: lyrics.entry, pending: false) }
        return lyrics
    }

    /// A new song: its lyrics are looked up while the lyrics show, and a loop that was started stays with the song before.
    func songStarted() {
        runRemoteTest()
        loopStart = nil
        lyricsTask?.cancel()
        lyricsTask = nil
        lyricsLookup = nil
        // A recording has no lyrics to find, and the record shows while it plays even when the lyrics stay on for
        // the songs after it.
        if lyricsShown, !playsRecording { findLyrics() }
    }

    /// One of the Mac's recordings plays, which has no lyrics and no instruments that the Mac separates.
    var playsRecording: Bool { song.map { Self.isRecording($0.entry) } ?? false }

    /// Asks the song's Mac for its lyrics, as the iPhone does (`GET /api/lyrics`). The iPhone's lines win when they
    /// arrive.
    private func findLyrics() {
        guard let song, let source else {
            lyricsLookup = .unavailable
            return
        }
        lyricsTask?.cancel()
        lyricsLookup = .loading
        let entry = song.entry
        lyricsTask = Task { [weak self] in
            guard let self else { return }
            let found = await Self.macLyrics(of: song, macs: macs, mac: source.mac, base: source.base)
            guard !Task.isCancelled, self.song?.entry == entry else { return }
            if let found {
                // Lines from the iPhone arrived first.
                if lyrics?.entry != entry {
                    lyrics = found.moved(to: lyricsTiming(of: found)?.shift)
                    shareLyricsTiming()
                }
                lyricsLookup = nil
            } else if lyrics?.entry != entry {
                lyricsLookup = .unavailable
            }
        }
    }

    private struct FoundLyrics: Decodable {
        struct Line: Decodable {
            let time: Double
            let text: String
        }

        /// `found`, `instrumental`, `notFound` or `failed`.
        let kind: String
        let lines: [Line]?
        let synced: Bool?
    }

    private static func macLyrics(of song: TVHandoff.Song, macs: TVMacs, mac: MacInfo, base: String?) async -> TVHandoff.Lyrics? {
        guard let route = await macs.route(for: mac, hint: base),
              var components = URLComponents(url: route.base, resolvingAgainstBaseURL: false)
        else { return nil }
        components.path = "/api/lyrics"
        var items = [URLQueryItem(name: "title", value: song.title), URLQueryItem(name: "artist", value: song.artist)]
        if !song.album.isEmpty { items.append(URLQueryItem(name: "album", value: song.album)) }
        if song.duration > 0 { items.append(URLQueryItem(name: "duration", value: String(format: "%.3f", song.duration))) }
        components.queryItems = items
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue(mac.key, forHTTPHeaderField: MacReach.keyHeader)
        request.timeoutInterval = 30
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            let answer = try JSONDecoder().decode(FoundLyrics.self, from: data)
            guard answer.kind == "found", let lines = answer.lines, !lines.isEmpty else { return nil }
            return TVHandoff.Lyrics(entry: song.entry, lines: lines.map { LyricLine(time: $0.time, text: $0.text) },
                                    estimated: answer.synced != true)
        } catch {
            log.notice("lyrics of \(song.title, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    // MARK: Changes

    /// A change of the Siri Remote: it plays at once, and the next report tells the iPhone to take it.
    private func remoteChange(_ edit: (inout TVHandoff.Changes) -> Void) {
        var next = changes
        edit(&next)
        guard next != changes else { return }
        remoteChanges += 1
        apply(next)
    }

    /// A lock changed: the report tells the iPhone at once.
    private func remoteChanged() {
        remoteChanges += 1
        onChange?()
    }

    // MARK: Test

    @MainActor private static var remoteTestStarted = false

    /// `--test-remote=key+1@6,lock-key@8,next@12` does those Siri Remote actions that many seconds after the first song
    /// starts, for a test of the hand-over without a remote. The actions: `next`, `previous`, `shuffle`, `in-order`, `key+1`,
    /// `key-1`, `tempo+1`, `tempo-1`, `vocals`, `loop`, `lyrics`, `lock-key`, `lock-tempo`, `lock-instruments`,
    /// `later`, `earlier`.
    func runRemoteTest() {
        #if DEBUG
            guard !Self.remoteTestStarted, let plan = Self.argument("--test-remote") else { return }
            Self.remoteTestStarted = true
            for step in plan.split(separator: ",") {
                let parts = step.split(separator: "@")
                guard parts.count == 2, let seconds = Double(parts[1]) else { continue }
                let action = String(parts[0])
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(seconds))
                    guard let self else { return }
                    log.notice("test remote: \(action, privacy: .public)")
                    switch action {
                    case "next": nextSong()
                    case "previous": previousSong(restart: false)
                    case "shuffle": shuffle()
                    case "in-order": playInOrder()
                    case "key+1": setSemitones(changes.semitones + 1)
                    case "key-1": setSemitones(changes.semitones - 1)
                    case "tempo+1": setSpeed(changes.speed + 0.01)
                    case "tempo-1": setSpeed(changes.speed - 0.01)
                    case "vocals": toggleVocals()
                    case "loop": pressLoop()
                    case "lyrics": toggleLyrics()
                    case "later": moveLyrics(by: LyricsShift.step)
                    case "earlier": moveLyrics(by: -LyricsShift.step)
                    case "lock-key": toggleKeepKey()
                    case "lock-tempo": toggleKeepTempo()
                    case "lock-instruments": toggleKeepInstruments()
                    default: log.error("test remote: unknown action \(action, privacy: .public)")
                    }
                }
            }
        #endif
    }

    /// Asks the iPhone that drives the TV for the next or the previous song, which it hands over as usual.
    func askPhone(_ request: TVHandoff.Request) {
        if mockPhoneAnswers(request) { return }
        onRequest?(request)
    }

    // MARK: Mock

    /// With `--mock-now-playing`: `--mock-locks=key,tempo,instruments` turns those locks on, `--mock-queue` acts as if an iPhone had songs before
    /// and after this one, `--mock-phone-list` as if it also sent the songs of its list, `--mock-shuffled` as if it
    /// played them shuffled, and `--mock-loop-start=8` as if Loop had been picked once at 8 seconds.
    func remoteMocks() {
        if let names = Self.argument("--mock-locks")?.split(separator: ",").map(String.init) {
            locks = TVHandoff.Locks(key: names.contains("key"), tempo: names.contains("tempo"), instruments: names.contains("instruments"))
            keptKey = locks.key ? heardKey : nil
        }
        if Self.argument("--mock-queue") != nil { phoneQueue = TVHandoff.Queue(hasPrevious: true, hasNext: true, canShuffle: true, shuffled: false) }
        if Self.argument("--mock-shuffled") != nil { phoneQueue = TVHandoff.Queue(hasPrevious: true, hasNext: true, canShuffle: true, shuffled: true) }
        if Self.argument("--mock-phone-list") != nil, let song {
            let names = ["Low Tide", song.title, "Lanterns Along the Harbour Wall", "Salt and Cedar", "Undertow", "Harbour Bells"]
            var queue = TVHandoff.Queue(hasPrevious: true, hasNext: true, canShuffle: true, shuffled: false)
            queue.songs = names.enumerated().map { i, name in
                TVHandoff.Listed(id: "phone:\(i)", title: name, artist: i == 4 ? "Mara Quill" : song.artist,
                                 album: i == 4 ? "Night Swims" : song.album, duration: 180 + Double(i * 23), trackNumber: i + 1)
            }
            queue.index = 1
            queue.title = song.album
            queue.artist = song.artist
            phoneQueue = queue
        }
        loopStart = Self.argument("--mock-loop-start").flatMap(Double.init)
        if lyrics != nil { lyricsShown = Self.argument("--mock-lyrics") != nil }
        if Self.argument("--mock-lyrics-lookup") == "loading" { lyricsShown = true; lyricsLookup = .loading }
        if Self.argument("--mock-lyrics-lookup") == "unavailable" { lyricsShown = true; lyricsLookup = .unavailable }
    }
}

extension TVHandoff.Lyrics {
    /// The times that a shift of these lyrics belongs to.
    var mark: String { LyricsShift.mark(of: lines, shift: shift ?? 0) }

    /// The same lyrics moved by another shift, nil for none.
    func moved(to shift: Double?) -> Self {
        var moved = self
        moved.lines = LyricsShift.moved(lines, by: (shift ?? 0) - (self.shift ?? 0))
        moved.shift = shift
        return moved
    }
}

extension TVHandoff.Changes {
    mutating func setVolume(_ volume: Float, of stem: Stem) {
        if volumes.count < Stem.allCases.count {
            volumes += [Float](repeating: 1, count: Stem.allCases.count - volumes.count)
        }
        volumes[stem.rawValue] = volume
        // Every instrument at 100% is the song as it is, which needs no stems.
        if !instrumentsChanged { volumes = [] }
    }
}
