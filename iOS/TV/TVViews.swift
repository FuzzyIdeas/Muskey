import SwiftUI

/// The TV's screens: the library of the Mac that an iPhone shared with it, Now Playing, or the wait for an iPhone to
/// share a Mac.
struct TVRootView: View {
    @Environment(TVPlayer.self) private var player
    @Environment(TVLibrary.self) private var library
    @Environment(TVMacs.self) private var macs
    /// Now Playing covers the library. A song that a person starts shows it, and the Back button hides it again.
    @State private var nowPlaying = false

    private enum Screen: Equatable { case library, nowPlaying, waiting }

    private var screen: Screen {
        if player.song != nil, nowPlaying || macs.macs.isEmpty && !TVMockLibrary.enabled { return .nowPlaying }
        return macs.macs.isEmpty && !TVMockLibrary.enabled ? .waiting : .library
    }

    var body: some View {
        let screen = screen
        ZStack {
            switch screen {
            case .nowPlaying:
                if let song = player.song {
                    TVNowPlaying(song: song)
                        .transition(.opacity)
                        .focusable()
                        .focusEffectDisabled()
                        .onPlayPauseCommand { player.togglePlay() }
                        // Back to the albums, while the music plays on.
                        .onExitCommand(perform: macs.macs.isEmpty && !TVMockLibrary.enabled ? nil : { nowPlaying = false })
                        .background {
                            TVRemoteGestures(skip: { player.skip(by: $0) }, select: { player.togglePlay() }, scrub: { player.scrub($0) })
                        }
                }
            case .library:
                TVLibraryScreen { nowPlaying = true }
                    .transition(.opacity)
            case .waiting:
                TVWaiting()
                    .transition(.opacity)
                    .focusable()
                    .focusEffectDisabled()
            }
        }
        .animation(.easeInOut(duration: 0.4), value: player.song?.entry)
        .animation(.easeInOut(duration: 0.4), value: screen)
        // The waiting screen is only as big as its text, and the backdrop takes the size of the view that it sits behind.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Under the waiting screen too, so the colours don't fade out and in again between songs. It sits in the
        // background of the screens to learn where Now Playing puts the record. The library has the plain background
        // of the iPhone's songs face behind its sleeves.
        .backgroundPreferenceValue(TVRecordFrame.self) { anchor in
            GeometryReader { box in
                TVBackdrop(record: anchor.map { box[$0] })
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .opacity(screen == .library ? 0 : 1)
        }
        .background(Theme.background.ignoresSafeArea())
        // Also a play that a Top Shelf item started as it launched the app, before this view showed.
        .onChange(of: player.starts, initial: true) { if player.starts > 0 { nowPlaying = true } }
        // A click on an album of the Top Shelf.
        .onChange(of: library.shownAlbumID) { _, id in if id != nil { nowPlaying = false } }
        .onChange(of: macs.macs.first?.id, initial: true) { library.refresh() }
        .task {
            guard let seconds = TVMockLibrary.argument("--mock-back").flatMap(Double.init) else { return }
            try? await Task.sleep(for: .seconds(seconds))
            nowPlaying = false
        }
    }
}

/// No Mac was shared with this TV yet. An iPhone or iPad that picks the TV in its Output menu shares its Mac with it.
struct TVWaiting: View {
    var body: some View {
        VStack(spacing: 32) {
            Image(systemName: "macbook.and.iphone")
                .font(.system(size: 120, weight: .light))
                .foregroundStyle(Theme.muted)
            Text("Waiting for a Mac")
                .font(Theme.font(56, .bold))
                .foregroundStyle(Theme.ink)
            Text("Pick this Apple TV in the Output menu of Muskey on an iPhone or iPad")
                .font(Theme.font(32, .medium))
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
            Text("The iPhone shares its pairing with the Mac. From then on, the Apple TV plays the Mac's albums without the iPhone.")
                .font(Theme.font(26, .medium))
                .foregroundStyle(Theme.muted.opacity(0.8))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 1100)
        }
        .padding(120)
    }
}

/// Now Playing, laid out as the iPhone's and iPad's player face: the record in the middle with the title under it, a
/// little above the middle of the room over the waveform, and the waveform along the bottom as the seek bar.
struct TVNowPlaying: View {
    @Environment(TVPlayer.self) private var player
    let song: TVHandoff.Song

    /// The record's size on a screen of 1920 by 1080 points: about half of its height, read from a sofa.
    static let recordSize: CGFloat = 500
    /// The seek bar's width, and the widest that the title gets before it scrolls.
    static let waveWidth: CGFloat = 1400

    var body: some View {
        VStack(spacing: 0) {
            RaisedCenter {
                VStack(spacing: 0) {
                    // The lyrics take the record's place while the iPhone shows them, as the lyrics face of the
                    // iPhone does.
                    ZStack {
                        if let lyrics = player.lyrics {
                            TVLyrics(lyrics: lyrics)
                                .transition(.opacity)
                        } else {
                            TVRecord(size: Self.recordSize)
                                .transition(.opacity)
                        }
                    }
                    .frame(width: Self.waveWidth, height: Self.recordSize)
                    .animation(.easeInOut(duration: 0.35), value: player.lyrics == nil)
                    // The record is centred in this row and as tall as it, which is all the backdrop needs: the
                    // row's centre and the smaller of its sides.
                    .anchorPreference(key: TVRecordFrame.self, value: .bounds) { $0 }
                    SongNames(title: song.title, artist: subtitle, titleFont: Theme.font(56, .heavy), artistFont: Theme.font(34, .semibold),
                              tracking: -0.56, spacing: 6)
                        .frame(width: Self.waveWidth)
                        .padding(.top, 30)
                    TVChangesLine()
                        .padding(.top, 14)
                    TVStatusLine()
                        .padding(.top, 12)
                }
            }
            TVWaveform()
                .frame(width: Self.waveWidth)
                .padding(.bottom, 10)
        }
    }

    private var subtitle: String {
        [song.artist, song.album].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// The lyrics as the iPhone shows them, large enough to sing along from a sofa: the line sung now in honey and a little
/// larger, the lines around it dimmer and softer the further they are, scrolling with the song. Lyrics with estimated
/// times scroll by without a line marked as sung.
struct TVLyrics: View {
    @Environment(TVPlayer.self) private var player
    let lyrics: TVHandoff.Lyrics

    var body: some View {
        // Ten readings a second find the line that is sung within a tenth of a second of the music.
        TimelineView(.animation(minimumInterval: 0.1, paused: !player.playing)) { _ in
            let time = player.heardTime
            let focus = lyrics.lines.lastIndex { $0.time <= time }
            TVLyricLines(lines: lyrics.lines, focus: focus, marked: !lyrics.estimated)
        }
    }
}

private struct TVLyricLines: View {
    let lines: [LyricLine]
    /// The line that started last, which the lines scroll to.
    let focus: Int?
    /// The focused line is marked as sung, in honey.
    let marked: Bool
    @State private var position = ScrollPosition(idType: Int.self)

    static let fontSize: CGFloat = 60
    /// The current line sits a little above the middle, so more of the lines to come show under it.
    static let anchor = UnitPoint(x: 0.5, y: 0.4)

    var body: some View {
        GeometryReader { box in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(lines.indices, id: \.self) { i in
                        let distance = focus.map { i - $0 } ?? 1
                        let sung = marked && i == focus
                        Text(lines[i].text)
                            .font(Theme.font(Self.fontSize, .heavy))
                            .foregroundStyle(sung ? Theme.honeyText : Theme.ink.opacity(LyricsLook.opacity(distance)))
                            .multilineTextAlignment(.leading)
                            .frame(width: box.size.width / LyricsLook.lift, alignment: .leading)
                            .scaleEffect(sung ? LyricsLook.lift : 1, anchor: .leading)
                            // The iPhone's blur, for lines more than twice as large.
                            .blur(radius: LyricsLook.blur(distance) * 2)
                            .padding(.vertical, 12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(i)
                    }
                }
                .scrollTargetLayout()
                .padding(.top, box.size.height * Self.anchor.y)
                .padding(.bottom, box.size.height * (1 - Self.anchor.y))
                .animation(.spring(duration: 0.45, bounce: 0.12), value: focus)
            }
            .scrollPosition($position, anchor: Self.anchor)
            .scrollIndicators(.hidden)
            // The Siri Remote's swipes scrub the song, and the lines follow it.
            .scrollDisabled(true)
            .onAppear {
                // On the line that is sung, without scrolling there from the first line.
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { position.scrollTo(id: focus ?? 0, anchor: Self.anchor) }
            }
            .onChange(of: focus) {
                withAnimation(.spring(duration: 0.55, bounce: 0.1)) {
                    position.scrollTo(id: focus ?? 0, anchor: Self.anchor)
                }
            }
            .mask {
                // The lines fade out towards the top and the bottom, with no edge to the area that holds them.
                LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: 0.2),
                    .init(color: .black, location: 0.8),
                    .init(color: .clear, location: 1),
                ], startPoint: .top, endPoint: .bottom)
            }
        }
    }
}

/// The record of the iPhone's player face, with the cover as its label. It turns while the song is heard, faster or
/// slower with the tempo, and keeps its angle through a pause, with the play glyph over the label.
struct TVRecord: View {
    @Environment(TVPlayer.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let size: CGFloat
    @State private var spin = RecordSpin()

    var body: some View {
        let turning = player.playing && !reduceMotion
        // Still while it loads, without the paused look, since the song is about to play.
        let stopped = player.phase == .ready && (player.paused || player.ended)
        ZStack {
            Vinyl(size: size)
            // Only the label turns: the grooves are circles and the light stays where it is.
            TimelineView(.animation(paused: !turning)) { context in
                RecordLabel(image: player.cover, size: size * 0.54, state: stopped ? .paused : .playing)
                    .rotationEffect(.degrees(spin.angle(at: context.date)))
            }
            RecordSpindle(side: size * 0.03)
            RecordSheen()
            RecordGlyph(playing: false, shown: stopped, size: size)
                .animation(.easeOut(duration: 0.2), value: stopped)
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(player.song?.title ?? ""))
        .onAppear { spin.set(playing: turning, rate: player.speed) }
        .onChange(of: turning) { spin.set(playing: turning, rate: player.speed) }
        .onChange(of: player.speed) { spin.set(playing: turning, rate: player.speed) }
    }
}

/// What the TV does when it isn't just playing: a dot and a few words, red for a failure.
struct TVStatusLine: View {
    @Environment(TVPlayer.self) private var player

    var body: some View {
        if let (text, failed) = status {
            HStack(spacing: 14) {
                Circle()
                    .fill(failed ? Theme.failed : Theme.muted)
                    .frame(width: 14, height: 14)
                Text(text)
                    .font(Theme.font(30, .semibold))
                    .foregroundStyle(failed ? Theme.failedText : Theme.muted)
            }
        }
    }

    private var status: (LocalizedStringKey, Bool)? {
        let mac = player.macName ?? "Mac"
        switch player.phase {
        case .waiting: return nil
        case .connecting: return ("Connecting to \(mac)", false)
        case .loading:
            guard let loaded = player.loaded, loaded < 1 else { return ("Loading", false) }
            return ("Loading \(Int((loaded * 100).rounded(.down)))%", false)
        case .ready:
            if player.stemsFailed { return ("Couldn't separate instruments", true) }
            if let separating = player.separating { return ("Separating instruments \(Int((separating * 100).rounded(.down)))%", false) }
            return player.paused && !player.ended ? ("Paused", false) : nil
        case .failed(.macUnreachable): return ("\(mac) not reachable", true)
        case .failed(.unplayable): return ("Couldn't play the song", true)
        }
    }
}

/// What plays differently from the song as it is, as names with their values: the key, the tempo, the loop and the
/// instruments. Hidden while the song plays as it is.
struct TVChangesLine: View {
    @Environment(TVPlayer.self) private var player

    var body: some View {
        let parts = Self.parts(of: player.changes)
        if !parts.isEmpty {
            Text(parts.joined(separator: " · "))
                .font(Theme.font(30, .semibold))
                .monospacedDigit()
                .foregroundStyle(Theme.honeyText)
                .lineLimit(1)
        }
    }

    static func parts(of changes: TVHandoff.Changes) -> [String] {
        var parts: [String] = []
        let shift = changes.semitones
        if shift != 0 { parts.append(String(localized: "Key \(shift > 0 ? "+\(shift)" : "−\(-shift)")")) }
        if abs(changes.speed - 1) > 0.001 { parts.append(String(localized: "Tempo \(speedText(changes.speed))")) }
        if let loop = changes.loopRange {
            parts.append(String(localized: "Loop \(TVWaveform.time(loop.lowerBound)) to \(TVWaveform.time(loop.upperBound))"))
        }
        if changes.instrumentsChanged {
            let changed = Stem.allCases.filter { abs(changes.volume(of: $0) - 1) > 0.001 }
            if changed.count == 1, let stem = changed.first, changes.volume(of: stem) < 0.01 {
                parts.append(String(localized: "\(stem.name) off"))
            } else {
                parts.append(String(localized: "Instruments changed"))
            }
        }
        return parts
    }

    /// The tempo as the iPhone's Tempo section writes it: "0.9x", "1.15x".
    static func speedText(_ speed: Double) -> String {
        var text = String(format: "%.2f", speed)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text + "x"
    }
}

/// The song's waveform as the seek bar, drawn as the iPhone draws it (WaveBars): the played part in the bright colour,
/// the playhead with its light that moves with the music, and the loop's band. A swipe on the Siri Remote moves the
/// playhead to the moment that it points at, and the song goes there once the finger lifts.
struct TVWaveform: View {
    @Environment(TVPlayer.self) private var player
    @Environment(\.displayScale) private var scale
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let height: CGFloat = 110

    var body: some View {
        let scrubbing = player.scrubPosition != nil
        // About 30 frames a second while the song plays, for the light around the playhead, and a few with Reduce
        // Motion, which keeps the light still.
        TimelineView(.animation(minimumInterval: reduceMotion ? 1.0 / 12 : 1.0 / 30, paused: !player.playing && !scrubbing)) { _ in
            let duration = max(0, player.duration)
            let position = min(player.scrubPosition ?? player.heardTime, duration > 0 ? duration : .infinity)
            VStack(spacing: 16) {
                GeometryReader { box in
                    ZStack(alignment: .topLeading) {
                        bars(size: box.size, position: position, duration: duration)
                        if duration > 0 {
                            Capsule()
                                .fill(Theme.ink)
                                .frame(width: 4, height: box.size.height + 12)
                                .offset(x: CGFloat(position / duration) * box.size.width - 2, y: -6)
                        }
                    }
                }
                .frame(height: Self.height)
                HStack {
                    Text(Self.time(position))
                    Spacer()
                    Text("-" + Self.time(max(0, duration - position)))
                }
                .font(Theme.font(28, .semibold))
                .monospacedDigit()
                .foregroundStyle(scrubbing ? Theme.ink : Theme.muted)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Position")
        .accessibilityValue("\(Self.time(player.position)) of \(Self.time(player.duration))")
    }

    private func bars(size: CGSize, position: Double, duration: Double) -> some View {
        let style = WaveStyle.current
        let pitch = style.pitch(scale: scale)
        let grid = WaveBars.columnLevels([player.wave ?? []], width: size.width, range: (0, max(duration, 0.001)), duration: duration,
                                         pitch: pitch)
        let xOf = { (t: Double) in Float(t / max(0.001, duration) * size.width) }
        let head: Float = duration > 0 ? xOf(position) : -1000
        let loop = player.changes.loopRange
        let marks = loop.map { SIMD4<Float>(head, xOf($0.lowerBound), xOf($0.upperBound), 1) } ?? SIMD4<Float>(head, 0, 0, 0)
        let moves = player.playing && !reduceMotion
        let meter = moves ? player.heardMeter : (level: Float(0), pulse: Float(0))
        let motion = SIMD4<Float>(meter.level, meter.pulse, moves ? 1 : 0, scheme == .dark ? 1 : 0)
        return WaveBars(size: size, levels: grid.levels, columns: grid.columns, offset: grid.offset, rows: 1, pitch: pitch, marks: marks,
                        motion: motion, style: style)
            .frame(width: size.width, height: size.height)
            .allowsHitTesting(false)
    }

    /// Minutes and seconds, with hours before them from an hour on.
    static func time(_ seconds: Double) -> String {
        let total = Int(seconds.rounded(.down))
        let hours = total / 3600, minutes = total / 60 % 60, rest = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }
}
