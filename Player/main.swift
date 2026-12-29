// Muskey Player plays the songs that Muskey opens: files, and links that Muskey downloaded. It runs as an app of its
// own, so that Now Playing, the play key and every part of Muskey that listens to the Mac treat it like any music
// app. Muskey's taps leave Muskey's own process out, so a song that Muskey played itself would never be heard.
//
// Muskey writes one line per command to stdin:
//   open <json>    {"path": "/file.m4a", "title": "…", "artist": "…", "album": "…", "artwork": "/cover.jpg"}, with
//                  every field but the path optional. The title, artist, album and cover that the file carries fill
//                  in the rest, then the file name.
//   cancel         drops the song that `open` named while it is still read, before `ready`
//   play, pause, toggle, seek <seconds>
//   speed <rate>  every song plays at this rate from then on, faster or slower with its pitch, like a turntable
//                 (Muskey's pitch change shifts the pitch back to the key)
//   pitch <cents> every song plays this many cents higher or lower from then on, for a Mac where Muskey can't
//                 record the system's audio and its own pitch change can't run. 0 plays the songs in their key.
//   prepare <what>  how the songs opened from then on get ready for their stems, for the same Mac. With `places`, a
//                 seek lands exactly at its place. With `stems`, they also have the tap that plays the stems from their
//                 start, since a song that gets it later falls silent for half a second. `off` is for neither.
//   stems <json>  the stems of the song that plays take its place, each at its volume, for the same Mac: a
//                 `StemsRequest`, sent again at every change. `stems off` plays the song itself.
//   phone <rate> <pipe>  a phone listens in place of the Mac, for the same Mac: the player falls silent, and the sound of
//                 its songs, as it would be heard, is written into that named pipe as 16-bit stereo at that rate.
//                 `phone off` plays it on the Mac again.
//   next <json>   the song that plays right after this one, with no gap, in the form of `open`; `next off` drops it
//                 `open` and `next` take a `level` from 0 to 1 too, the volume of Loudness normalization for that song
//                 `open` takes a `fade` too, the seconds in which the song that plays fades out and this one fades in
//   pausefade <s> the seconds that a pause fades out over, and the play after it fades in
//   level <0…1>   the volume of the song that plays, for a level found after it started, reached over 0.3 seconds
// and reads one line per event from stdout:
//   ready <seconds>   the song plays, and lasts that long
//   advanced <seconds> <path>  the song given with `next` plays, right after the last one ended, and lasts that long
//   failed <reason>   the song can't be played
//   stemsfailed <path>  the file of stems at that path can't be read
//   ended             the song played to its end
//   moved <seconds>   the song moved to that place, for any move: Muskey's, Control Center's scrubber, Previous that
//                     starts the song over, or play at the end. Now Playing reports some of these seconds later.
//   at <seconds> <time> <rate>   with every report to Now Playing: the song was at that place at that Unix time and
//                     moves on at that rate. Now Playing stamps a report when it gets to it, about half a second later,
//                     so Muskey takes the song's place from these lines.
//   next, previous    the next or previous track command came, from the media keys, Control Center or Muskey's HUD;
//                     Muskey keeps the songs, so it opens the other one. Previous more than 3 seconds into a song
//                     starts it over, as music apps do, and says nothing.
// The player quits when stdin closes, which happens when Muskey quits or crashes.
import AppKit
import AVFoundation
import MediaPlayer

struct Request: Decodable {
    var path: String
    var title: String?
    var artist: String?
    var album: String?
    var artwork: String?
    /// Names a song whose file carries no title: the name of the file that a link points to.
    var name: String?
    /// The volume of loudness normalization, from 0 to 1.
    var level: Float?
    /// The seconds that the song that plays takes to fade out, and this one to fade in.
    var fade: Double?
}

final class Player: NSObject, NSApplicationDelegate {
    /// A queue of the song that plays and the one given with `next`, which follows it with no gap.
    private let player = AVQueuePlayer()
    /// The song that follows the one that plays: its item in the queue, what Now Playing shows for it, and its pitch tap.
    private var upcoming: (item: AVPlayerItem, info: [String: Any], duration: Double, tap: PitchTap?, path: String, level: Float)?
    /// The volume of the song that plays, and the glide to a new one.
    private var levelGlide: Task<Void, Never>?
    /// The volume of the song now. While a phone hears it, AVPlayer plays at 0. Muted, it would give the tap silence after a
    /// few seconds.
    private var volume: Float = 1 {
        didSet { player.volume = phone == nil ? volume : 0 }
    }
    /// The volume that the song that plays has outside of a fade.
    private var level: Float = 1
    /// A song is read or waits for the fade-out of the one before it, and the level that arrived for it meanwhile.
    private var opening = false
    private var arrivedLevel: Float?
    private var fadingOut = false
    private var pauseFade: Double = 0
    /// A pause fades the song out, and the player stops after it.
    private var pausing = false
    /// The song was paused at volume 0, and fades in when it plays again.
    private var pausedQuiet = false
    /// The song plays, or is about to be heard. During the fade of a pause it doesn't, though the player still runs.
    private var playing: Bool { player.rate > 0 && !pausing }
    private var preparing = 0
    private var itemObserver: NSKeyValueObservation?
    private var info: [String: Any] = [:]
    private var opened = 0
    /// Says `ended` when the song that plays reaches its end.
    private var endWatch: Task<Void, Never>?
    private var rateObserver: NSKeyValueObservation?
    /// The rate that play starts the song at, from `speed`.
    private var speed: Float = 1
    /// The region loop: where it starts, and the observer that moves the song back there at its end.
    private var loopStart: Double?
    /// Counts the moves of the song, so that only the last one gets its second report.
    private var moves = 0
    private var loopObserver: Any?
    /// The cents from `pitch`, and the tap that shifts the song that plays by them, once one had to.
    private var pitchCents: Float = 0
    private var pitchTap: PitchTap?
    /// From `prepare`: the songs that open get exact places, and the tap of the stems.
    private var exactPlaces = false, stemsAhead = false
    /// The stems from `stems`, and their file.
    private var stems: StemsRequest?
    private var stemsFile: StemsFile?
    /// From `phone`: a phone hears the songs in place of the Mac.
    private var phone: PhoneFeed?
    private var phoneTimer: Timer?
    /// The path of the song that plays, as `open` or `next` gave it.
    private var path: String?

    func applicationDidFinishLaunching(_: Notification) {
        updateActionAtEnd()
        let commands = MPRemoteCommandCenter.shared()
        commands.playCommand.addTarget { [self] _ in play(true) }
        commands.pauseCommand.addTarget { [self] _ in play(false) }
        commands.togglePlayPauseCommand.addTarget { [self] _ in play(!playing) }
        // Control Center's scrubber, and the moves that Muskey asks for through MediaRemote, like karaoke's restart.
        commands.changePlaybackPositionCommand.addTarget { [self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            seek(to: event.positionTime)
            return .success
        }
        commands.nextTrackCommand.addTarget { [self] _ in
            say("next")
            return .success
        }
        commands.previousTrackCommand.addTarget { [self] _ in
            if player.currentTime().seconds > 3 { seek(to: 0) } else { say("previous") }
            return .success
        }
        for command in [commands.skipForwardCommand, commands.skipBackwardCommand] {
            command.isEnabled = false
        }
        rateObserver = player.observe(\.rate, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.report() }
        }
        itemObserver = player.observe(\.currentItem, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.advanceIfNeeded() }
        }
        readCommands()
    }

    private func readCommands() {
        let input = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: .main)
        var buffer = Data()
        input.setEventHandler { [self] in
            var chunk = [UInt8](repeating: 0, count: 65536)
            let count = read(STDIN_FILENO, &chunk, chunk.count)
            guard count > 0 else { exit(0) }
            buffer.append(contentsOf: chunk[0 ..< count])
            while let newline = buffer.firstIndex(of: 10) {
                let line = String(decoding: buffer[buffer.startIndex ..< newline], as: UTF8.self)
                buffer.removeSubrange(buffer.startIndex ... newline)
                handle(line)
            }
        }
        input.resume()
        commandSource = input
    }

    private var commandSource: DispatchSourceRead?

    private func handle(_ line: String) {
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        switch parts.first {
        case "open":
            guard parts.count == 2, let request = try? JSONDecoder().decode(Request.self, from: Data(parts[1].utf8)) else { return say("failed bad request") }
            open(request)
        case "next":
            let request = parts.count == 2 ? try? JSONDecoder().decode(Request.self, from: Data(parts[1].utf8)) : nil
            queueNext(request)
        case "level":
            if parts.count == 2, let level = Float(parts[1]), (0 ... 1).contains(level) { setLevel(level) }
        // The song being read is dropped, and the one that plays goes on.
        case "cancel":
            opened += 1
            stayOn()
        case "pausefade":
            if parts.count == 2, let seconds = Double(parts[1]), (0 ... 2).contains(seconds) { pauseFade = seconds }
        case "play": _ = play(true)
        case "pause": _ = play(false)
        case "toggle": _ = play(!playing)
        case "seek":
            if parts.count == 2, let seconds = Double(parts[1]) { seek(to: seconds) }
        case "speed":
            if parts.count == 2, let rate = Float(parts[1]), (0.25 ... 4).contains(rate) { setSpeed(rate) }
        case "pitch":
            if parts.count == 2, let cents = Float(parts[1]), (-2400 ... 2400).contains(cents) { setPitch(cents) }
        case "prepare":
            stemsAhead = parts.count == 2 && parts[1] == "stems"
            exactPlaces = stemsAhead || parts.count == 2 && parts[1] == "places"
        case "stems":
            setStems(parts.count == 2 ? try? JSONDecoder().decode(StemsRequest.self, from: Data(parts[1].utf8)) : nil)
        case "phone":
            let words = line.split(separator: " ", maxSplits: 2).map(String.init)
            setPhone(words.count == 3 ? Double(words[1]).flatMap { PhoneFeed(pipe: words[2], rate: $0) } : nil)
        case "tags":
            // `tags {json}` names the song that plays again after an edit of its tags, without opening it again.
            guard parts.count == 2, !info.isEmpty, let tags = try? JSONDecoder().decode(Request.self, from: Data(parts[1].utf8)) else { return }
            if let title = tags.title { info[MPMediaItemPropertyTitle] = title }
            info[MPMediaItemPropertyArtist] = tags.artist
            info[MPMediaItemPropertyAlbumTitle] = tags.album
            if let path = tags.artwork, let cover = NSImage(contentsOfFile: path) {
                info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: cover.size) { _ in cover }
            }
            report()
        case "loop":
            // `loop A B` repeats the song from A to B seconds, and `loop off` lets it play on.
            setLoop(parts.count == 2 ? parts[1].split(separator: " ").compactMap { Double($0) } : [])
        default: break
        }
    }

    private func open(_ request: Request) {
        opened += 1
        let current = opened
        opening = true
        arrivedLevel = nil
        Task { @MainActor in
            do {
                // A song that was cancelled or replaced meanwhile says nothing.
                guard let prepared = try await prepare(request, still: { current == self.opened }) else { return }
                // Only a song that is heard fades out. One that ended or is paused leaves at once.
                let fade = playing && volume > 0 ? request.fade ?? 0 : 0
                if fade > 0 {
                    // The old song's end during its fade isn't the end of this one, and nothing follows it.
                    endWatch?.cancel()
                    dropUpcoming()
                    fadingOut = true
                    say(String(format: "fading %.3f", fade))
                    await glide(to: 0, over: fade).value
                    guard current == self.opened else { return }
                    fadingOut = false
                }
                opening = false
                self.info = prepared.info
                pitchTap = prepared.tap
                path = request.path
                // The song given with `next` was for the song that this one replaces.
                dropUpcoming()
                watchEnd(of: prepared.item)
                setLoop([])
                player.removeAllItems()
                phone?.move(to: 0)
                player.insert(prepared.item, after: nil)
                applyStems()
                levelGlide?.cancel()
                pausing = false
                pausedQuiet = false
                level = arrivedLevel ?? request.level ?? 1
                volume = fade > 0 ? 0 : level
                player.play()
                if fade > 0 { glide(to: level, over: fade) }
                report()
                reportAgain()
                say(String(format: "ready %.3f", prepared.duration))
            } catch {
                guard current == opened else { return }
                stayOn()
                say("failed \(error.localizedDescription.replacingOccurrences(of: "\n", with: " "))")
            }
        }
    }

    /// Reads a song for `open` or `next`: whether it plays, its length, and the title, artist, album and cover that Now
    /// Playing shows. Nil once `still` says that it isn't wanted anymore.
    @MainActor private func prepare(_ request: Request, still: @escaping () -> Bool) async throws -> (item: AVPlayerItem, info: [String: Any], duration: Double, tap: PitchTap?)? {
        let url = URL(fileURLWithPath: request.path)
        // Without the precise timing, a seek in a FLAC or in an MP3 with a variable bit rate lands beside its place, and the
        // stems no longer match the song. With it, the first long seek in such a file of an hour takes 1 to 2 seconds.
        let asset = AVURLAsset(url: url, options: exactPlaces ? [AVURLAssetPreferPreciseDurationAndTimingKey: true] : nil)
        let playable = try await asset.load(.isPlayable)
        guard still() else { return nil }
        guard playable else { throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "not playable"]) }
        let duration = try await asset.load(.duration).seconds
        guard still() else { return nil }
        let read = await Self.metadata(asset, name: request.name ?? url.deletingPathExtension().lastPathComponent)
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: request.title ?? read.title,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let artist = request.artist ?? read.artist { info[MPMediaItemPropertyArtist] = artist }
        if let album = request.album ?? read.album { info[MPMediaItemPropertyAlbumTitle] = album }
        var cover = request.artwork.flatMap { NSImage(contentsOfFile: $0) } ?? read.artwork
        if cover == nil { cover = await Self.frame(asset, duration: duration) }
        if let cover {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: cover.size) { _ in cover }
        }
        guard still() else { return nil }
        let item = AVPlayerItem(asset: asset)
        // Faster or slower with the pitch, which Muskey's Rubber Band shifts back in one pass with any key
        // change: of the stretches tried, this one kept the sound closest to the original.
        item.audioTimePitchAlgorithm = .varispeed
        var tap: PitchTap?
        if pitchCents != 0 || stemsAhead || phone != nil {
            let pitch = PitchTap(cents: cents(early: stemsAhead), early: stemsAhead)
            if let mix = await pitch.mix(for: asset) {
                if stemsAhead { item.audioTimePitchAlgorithm = .spectral }
                item.audioMix = mix
                tap = pitch
            }
            guard still() else { return nil }
        }
        return (item, info, duration, tap)
    }

    /// Says `ended` when the song reaches its end, unless a loop takes it back or the song given with `next` follows.
    private func watchEnd(of item: AVPlayerItem) {
        endWatch?.cancel()
        endWatch = Task { @MainActor [weak self] in
            for await _ in NotificationCenter.default.notifications(named: AVPlayerItem.didPlayToEndTimeNotification, object: item) {
                // A loop that reaches the end of the song starts over instead of letting the next song play.
                if let start = self?.loopStart {
                    self?.playFrom(start)
                    continue
                }
                // The queue went on into the song given with `next`, or is about to.
                if self?.player.currentItem !== item || (self?.upcoming != nil && self?.player.actionAtItemEnd == .advance) { continue }
                self?.report()
                self?.say("ended")
            }
        }
    }

    /// `next`: the song is read and put in the queue after the song that plays, or the queued one is dropped.
    private func queueNext(_ request: Request?) {
        preparing += 1
        let current = preparing
        dropUpcoming()
        guard let request, player.currentItem != nil else { return }
        let playing = opened
        Task { @MainActor in
            guard let prepared = try? await prepare(request, still: { current == self.preparing && playing == self.opened }),
                  let now = player.currentItem else { return }
            upcoming = (prepared.item, prepared.info, prepared.duration, prepared.tap, request.path, request.level ?? 1)
            player.insert(prepared.item, after: now)
            updateActionAtEnd()
        }
    }

    private func dropUpcoming() {
        guard let upcoming else { return }
        self.upcoming = nil
        if player.items().contains(upcoming.item) { player.remove(upcoming.item) }
        updateActionAtEnd()
    }

    /// The queue moves on at the end of a song only to the song given with `next`, and never in a loop. Otherwise the
    /// song stays at its end, paused, as Muskey expects.
    private func updateActionAtEnd() {
        player.actionAtItemEnd = upcoming != nil && loopStart == nil ? .advance : .pause
    }

    /// The queue moved on to the song given with `next`: it is the song that plays, for Now Playing and for Muskey.
    private func advanceIfNeeded() {
        guard let upcoming, player.currentItem === upcoming.item else { return }
        self.upcoming = nil
        preparing += 1
        levelGlide?.cancel()
        level = upcoming.level
        volume = level
        // The song ended during the fade of a pause: the next one waits at its start.
        if pausing {
            pausing = false
            player.pause()
        }
        info = upcoming.info
        pitchTap = upcoming.tap
        syncCents()
        path = upcoming.path
        applyStems()
        watchEnd(of: upcoming.item)
        setLoop([])
        updateActionAtEnd()
        report()
        reportAgain()
        say(String(format: "advanced %.3f ", upcoming.duration) + upcoming.path)
        // A pitch asked for after the song was read goes on it now.
        if pitchTap == nil, pitchCents != 0 { setPitch(pitchCents) }
    }

    /// The title, artist, album and cover that the file carries. A file without a title is named after the file, or
    /// after the file that its link points to, and a name like `Artist - Title` gives both.
    private static func metadata(_ asset: AVURLAsset, name: String) async -> (title: String, artist: String?, album: String?, artwork: NSImage?) {
        let items = (try? await asset.load(.commonMetadata)) ?? []
        func string(_ key: AVMetadataKey) async -> String? {
            guard let item = AVMetadataItem.metadataItems(from: items, withKey: key, keySpace: .common).first else { return nil }
            let value = try? await item.load(.stringValue)
            return value?.isEmpty == false ? value : nil
        }
        var title = await string(.commonKeyTitle)
        var artist = await string(.commonKeyArtist)
        let album = await string(.commonKeyAlbumName)
        var artwork: NSImage?
        if let item = AVMetadataItem.metadataItems(from: items, withKey: AVMetadataKey.commonKeyArtwork, keySpace: .common).first,
           let data = try? await item.load(.dataValue)
        {
            artwork = NSImage(data: data)
        }
        if title == nil {
            if artist == nil, let dash = name.range(of: " - ") {
                artist = String(name[..<dash.lowerBound]).trimmingCharacters(in: .whitespaces)
                title = String(name[dash.upperBound...]).trimmingCharacters(in: .whitespaces)
            } else {
                title = name
            }
        }
        return (title ?? name, artist, album, artwork)
    }

    /// A frame from a tenth of the way into a video, as the cover of a video without one.
    private static func frame(_ asset: AVURLAsset, duration: Double) async -> NSImage? {
        guard let tracks = try? await asset.loadTracks(withMediaType: .video), !tracks.isEmpty else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 600, height: 600)
        guard let image = try? await generator.image(at: CMTime(seconds: duration * 0.1, preferredTimescale: 600)).image else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    private func play(_ playing: Bool) -> MPRemoteCommandHandlerStatus {
        guard let item = player.currentItem else { return .noActionableNowPlayingItem }
        if playing {
            // Play at the end starts the song over, as music apps do. The song plays and is reported once the move is
            // done: reported right away, its time still read the end, and Muskey took the song for paused at its end
            // and stopped its output while the song played from the start.
            if item.currentTime() >= item.duration - CMTime(seconds: 0.2, preferredTimescale: 600) {
                playFrom(0)
                return .success
            }
            resume()
        } else if self.playing, pauseFade > 0, !fadingOut {
            pausing = true
            let fade = glide(to: 0, over: pauseFade)
            Task { @MainActor in
                await fade.value
                guard pausing, !fade.isCancelled else { return }
                pausing = false
                pausedQuiet = true
                player.pause()
                report()
            }
        } else if !pausing {
            player.pause()
        }
        report()
        return .success
    }

    /// Plays on, from the volume that a pause faded to.
    private func resume() {
        if pausing || pausedQuiet {
            pausing = false
            pausedQuiet = false
            glide(to: level, over: max(0.02, pauseFade))
        }
        player.play()
    }

    /// Moves the song to `seconds` and plays it from there once the move is done, and reports it only then. Reported
    /// at once, its time still read the end of the song, and Muskey took the song for paused at its end and stopped its
    /// output while the song played from the start.
    private func playFrom(_ seconds: Double) {
        pitchTap?.reset()
        phone?.move(to: max(0, seconds))
        say(String(format: "moved %.3f", max(0, seconds)))
        move(to: max(0, seconds)) { [weak self] in
            self?.resume()
            self?.report()
            self?.reportAgain()
        }
    }

    /// The player says when the song reaches the end of the loop, at the exact time, and the song moves back to its
    /// start without waiting for Muskey. Each move is reported like any seek, so the lyrics and the stems follow it.
    private func setLoop(_ ends: [Double]) {
        if let loopObserver { player.removeTimeObserver(loopObserver) }
        loopObserver = nil
        loopStart = nil
        defer { updateActionAtEnd() }
        guard ends.count == 2, ends[1] > ends[0] + 0.05 else { return }
        loopStart = ends[0]
        // A loop of the whole song goes back a moment before the end: at the end itself, the song stops before the
        // boundary is reached.
        let length = player.currentItem.map { $0.duration.seconds } ?? .infinity
        let end = NSValue(time: CMTime(seconds: length.isFinite ? min(ends[1], length - 0.05) : ends[1], preferredTimescale: 48000))
        loopObserver = player.addBoundaryTimeObserver(forTimes: [end], queue: .main) { [weak self] in
            guard let self, let start = loopStart else { return }
            seek(to: start)
        }
        // A snap can move the end a moment past the press, which the song can reach before the loop arrives here. The
        // boundary never fires for a time that already passed, and the song played on past the loop.
        if player.currentTime().seconds >= ends[1] { seek(to: ends[0]) }
    }

    /// A level that became known while its song plays, which the volume glides to, or while the song is still read or the
    /// one before it fades out, which it then starts with.
    private func setLevel(_ level: Float) {
        if opening {
            arrivedLevel = level
        } else {
            self.level = level
            if !pausing, !pausedQuiet { glide(to: level, over: 0.3) }
        }
    }

    /// The song that was read doesn't play after all: the one that plays goes on, at its level if it was fading out.
    private func stayOn() {
        opening = false
        guard fadingOut else { return }
        fadingOut = false
        if let item = player.currentItem { watchEnd(of: item) }
        glide(to: level, over: 0.3)
    }

    /// Moves the volume in small steps on a raised cosine, which starts and ends slowly, in place of a move that goes on.
    @discardableResult private func glide(to target: Float, over seconds: Double) -> Task<Void, Never> {
        levelGlide?.cancel()
        let from = volume
        let steps = max(1, Int(seconds / 0.02))
        let task = Task { @MainActor [weak self] in
            for step in 1 ... steps {
                try? await Task.sleep(for: .milliseconds(20))
                guard let self, !Task.isCancelled else { return }
                volume = from + (target - from) * (0.5 - 0.5 * cos(.pi * Float(step) / Float(steps)))
            }
        }
        levelGlide = task
        return task
    }

    /// Seeks that AVPlayer hasn't finished, and the place of the last one until its clock runs from there.
    private var seeks = 0
    private var landing: (place: Double, at: Date)?
    private var rateWaits = false

    private func move(to seconds: Double, then: @escaping @MainActor () -> Void) {
        seeks += 1
        landing = (seconds, Date())
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.seeks -= 1
                then()
            }
        }
    }

    /// Plays at the speed that was asked for. A new rate just as a seek ends can stop AVPlayer's clock at that place while the
    /// sound plays on, so the rate waits until the clock runs.
    private func syncRate() {
        guard player.rate > 0, player.rate != speed, !rateWaits else { return }
        if let landing, Date().timeIntervalSince(landing.at) < 1.5 {
            guard seeks == 0, player.currentTime().seconds > landing.place + 0.02 else {
                rateWaits = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
                    self?.rateWaits = false
                    self?.syncRate()
                    self?.syncCents()
                }
                return
            }
        }
        landing = nil
        player.rate = speed
    }

    private func setSpeed(_ rate: Float) {
        speed = rate
        player.defaultRate = rate
        syncRate()
        if pitchTap?.early == true { syncCents() }
        report()
    }

    /// The cents that a tap shifts the song by. The tap of the stems comes before the rate change, where a slowed song that
    /// is shifted up to its key would lose its treble. So AVPlayer keeps the key of those songs at every rate, and `pitch`,
    /// which counts on a song that drops with its rate, is taken off by that much.
    private func cents(early: Bool) -> Float {
        guard early else { return pitchCents }
        let cents = pitchCents + 1200 * log2(speed)
        return abs(cents) < 1.5 ? 0 : cents
    }

    /// Sets the cents of the song's tap. A tempo change arrives as a rate and a pitch, one right after the other, and the
    /// tap of the stems waits for both.
    private func syncCents() {
        // The key changes with the rate, or the song would play in another key until then.
        guard let pitchTap, !rateWaits else { return }
        guard pitchTap.early else { return pitchTap.cents = pitchCents }
        centsSync?.cancel()
        centsSync = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(40))
            guard !Task.isCancelled, let self, let pitchTap = self.pitchTap else { return }
            pitchTap.cents = cents(early: pitchTap.early)
        }
    }
    private var centsSync: Task<Void, Never>?

    /// The tap goes on the song that plays the first time its pitch has to change, and stays on it after that.
    private func setPitch(_ cents: Float) {
        pitchCents = cents
        if pitchTap != nil { return syncCents() }
        guard cents != 0, let item = player.currentItem else { return }
        attach(PitchTap(cents: cents), to: item)
    }

    private func attach(_ tap: PitchTap, to item: AVPlayerItem) {
        pitchTap = tap
        Task { @MainActor [weak self] in
            guard let mix = await tap.mix(for: item.asset) else { return }
            guard let self, self.pitchTap === tap, self.player.currentItem === item else { return }
            if tap.early { item.audioTimePitchAlgorithm = .spectral }
            item.audioMix = mix
        }
    }

    /// The speed that AVPlayer plays at, which can be the one before `speed` for a moment after a seek.
    private var playingSpeed: Double { Double(player.rate > 0 ? player.rate : speed) }

    /// The songs play for a phone, or on the Mac again. They need a tap for the phone, which stays with them.
    private func setPhone(_ feed: PhoneFeed?) {
        phone = feed
        HeardBlocks.wanted.store(feed != nil, ordering: .relaxed)
        player.volume = feed == nil ? volume : 0
        phoneTimer?.invalidate()
        phoneTimer = nil
        guard feed != nil else { return }
        HeardBlocks.speed.store(playingSpeed.bitPattern, ordering: .relaxed)
        if pitchTap == nil, let item = player.currentItem { attach(PitchTap(cents: pitchCents), to: item) }
        let timer = Timer(timeInterval: 0.02, repeats: true) { [weak self] _ in
            guard let self, let phone else { return }
            let position = player.currentTime().seconds
            guard position.isFinite else { return }
            HeardBlocks.speed.store(playingSpeed.bitPattern, ordering: .relaxed)
            phone.tick(PhoneFeed.Moment(blocks: pitchTap?.heard, position: position, volume: volume, speed: playingSpeed))
        }
        timer.tolerance = 0.002
        RunLoop.main.add(timer, forMode: .common)
        phoneTimer = timer
    }

    private func setStems(_ request: StemsRequest?) {
        if let request, stemsFile?.path != request.file || stemsFile?.frames != request.frames || stemsFile?.stems != request.gains.count {
            guard let file = StemsFile(request) else {
                stems = nil
                stemsFile = nil
                applyStems()
                return say("stemsfailed \(request.file)")
            }
            stemsFile = file
        }
        stems = request
        if request == nil { stemsFile = nil }
        applyStems()
    }

    /// The stems play only over their own song. The tap that they need takes the place of the one of a pitch change, and
    /// stays with the song.
    private func applyStems() {
        guard let stems, let stemsFile, stems.path == path, let item = player.currentItem else {
            pitchTap?.mixer.play(nil, from: nil)
            return
        }
        if pitchTap?.early != true { attach(PitchTap(cents: cents(early: true), early: true), to: item) }
        pitchTap?.mixer.play(stems, from: stemsFile)
    }

    private func seek(to seconds: Double) {
        pitchTap?.reset()
        phone?.move(to: max(0, seconds))
        say(String(format: "moved %.3f", max(0, seconds)))
        move(to: max(0, seconds)) { [weak self] in self?.report() }
        report(at: max(0, seconds))
        reportAgain()
    }

    /// Now Playing ignores a report whose elapsed time is the one it already holds, however long ago that one came: a
    /// region loop goes back to the same start on every pass, and the same file opened again starts at 0 like the
    /// last one. Control Center then showed the song playing on past the loop. A second report once the song has moved
    /// on gets through when the first one didn't. Muskey takes the time of a move from `moved` in any case.
    private func reportAgain() {
        moves += 1
        let move = moves
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, moves == move else { return }
            report()
        }
    }

    /// Tells Now Playing where the song is and whether it plays. Now Playing moves the time on by itself between reports.
    private func report(at position: Double? = nil) {
        guard !info.isEmpty else { return }
        let center = MPNowPlayingInfoCenter.default()
        var info = info
        let elapsed = position ?? player.currentTime().seconds
        let rate = playing ? Double(player.rate) : 0
        say(String(format: "at %.4f %.4f %.3f", elapsed, Date().timeIntervalSince1970, rate))
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
        info[MPNowPlayingInfoPropertyPlaybackRate] = rate
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = Double(speed)
        center.nowPlayingInfo = info
        center.playbackState = playing ? .playing : .paused
    }

    private func say(_ line: String) {
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }
}

let app = NSApplication.shared
let delegate = Player()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
