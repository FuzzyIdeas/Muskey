import SwiftUI

/// The TV's screens: the library of the Mac that an iPhone shared with it, Now Playing, or the wait for an iPhone to
/// share a Mac.
struct TVRootView: View {
    @Environment(TVPlayer.self) private var player
    @Environment(TVLibrary.self) private var library
    @Environment(TVMacs.self) private var macs
    /// Now Playing covers the library. A song that a person starts shows it, and the Back button hides it again. The
    /// song of `--mock-now-playing` shows it from the start, also on a TV that knows a Mac.
    @State private var nowPlaying = TVPlayer.mock != nil
    /// Now Playing enlarged its lyrics over the backdrop.
    @State private var backdropBlurred = false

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
                    // Now Playing focuses its record, its controls and its seek bar, and takes the remote's clicks and
                    // swipes itself (TVRemoteGestures inside it).
                    TVNowPlaying(song: song)
                        .transition(.opacity)
                        .onPlayPauseCommand { player.togglePlay() }
                        // Back to the albums, while the music plays on. An open row of controls closes first.
                        .onExitCommand(perform: macs.macs.isEmpty && !TVMockLibrary.enabled ? nil : { nowPlaying = false })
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
        // Another song fades in, except after Next or Previous, when Now Playing slides the records instead. The fade
        // ran after a swipe too, and the old title slid across and faded out under a record that had already landed.
        .animation(player.stepping ? nil : .easeInOut(duration: 0.4), value: player.song?.entry)
        .animation(.easeInOut(duration: 0.4), value: screen)
        // For the views that take the Siri Remote's presses and touches in UIKit: a screen that fades out keeps them on
        // the window for a moment, and they stop acting as soon as another screen shows.
        .onChange(of: screen, initial: true) { _, screen in
            TVScreenShown.nowPlaying = screen == .nowPlaying
            TVScreenShown.library = screen == .library
        }
        // The waiting screen is only as big as its text, and the backdrop takes the size of the view that it sits behind.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Under the waiting screen too, so the colours don't fade out and in again between songs. It sits in the
        // background of the screens to learn where Now Playing puts the record. The library has the plain background
        // of the iPhone's songs face behind its sleeves.
        .backgroundPreferenceValue(TVRecordFrame.self) { anchor in
            GeometryReader { box in
                // Frosted behind the enlarged lyrics, so the lines read over any look.
                TVBackdrop(record: anchor.map { box[$0] }, frosted: backdropBlurred && screen == .nowPlaying)
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .opacity(screen == .library ? 0 : 1)
            // With the screens in front of it, which the animation above doesn't reach back here from: a bright backdrop
            // appeared and went away from one frame to the next.
            .animation(.easeInOut(duration: 0.4), value: screen)
        }
        .onPreferenceChange(TVBackdropBlur.self) { backdropBlurred = $0 }
        .background(TVScratch())
        .background(Theme.background.ignoresSafeArea())
        // Also a play that a Top Shelf item started as it launched the app, before this view showed.
        .onChange(of: player.starts, initial: true) { if player.starts > 0 { nowPlaying = true } }
        // A click on an album of the Top Shelf.
        .onChange(of: library.shownAlbumID) { _, id in if id != nil { nowPlaying = false } }
        .onChange(of: macs.macs.first?.id, initial: true) { library.refresh() }
        // An iPhone sent its shelves and hidden albums with a song.
        .onChange(of: macs.shelves) { library.shelvesChanged() }
        // The Mac's lists, or the changes that an iPhone handed over with a song.
        .onChange(of: macs.marks) { library.shelvesChanged() }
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

extension View {
    /// A soft shadow that keeps text readable where a bright cover lies behind it, and doesn't show over a dark one.
    func overBackdrop() -> some View { shadow(color: .black.opacity(0.32), radius: 9, y: 1) }
}

/// Now Playing, laid out as the iPhone's and iPad's player face: the record in the middle with the title under it, a
/// little above the middle of the room over the controls, and the waveform along the bottom as the seek bar. The Siri
/// Remote's focus rests on the record, and moves down to the row of controls and the waveform (TVRemote.swift has
/// what the clicks and the swipes do on each).
struct TVNowPlaying: View {
    @Environment(TVPlayer.self) private var player
    @Environment(TVLibrary.self) private var library
    let song: TVHandoff.Song
    /// The artist, the times and the other quiet text over the backdrop. The usual muted grey is hard to read over a
    /// bright cover.
    static let quietInk = Theme.ink.opacity(0.86)
    @State private var remote = TVRemoteState()
    @FocusState private var focus: TVFocus?
    /// A swipe on the touch surface: which way it goes, decided once it moved far enough, and the value that it slides
    /// from.
    @State private var swipe: (horizontal: Bool, from: Double, began: Date)?
    /// A swipe up or down on Key or Tempo in the row of controls is moving the focus to the record or the waveform,
    /// which take the focus again for it.
    @State private var leavingRow = false
    /// When the record last took the focus. A swipe up turns the record over only when the record had the focus before
    /// the swipe started, so the swipe that brings the focus to the record never also turns it.
    @State private var recordFocused = Date.distantPast
    /// The lyrics fill most of the screen, over a blurred backdrop, with smaller controls under them and a thin
    /// waveform: from the moment that the focus goes up to them from the controls, until the focus reaches the waveform,
    /// Back, or the lyrics are turned off.
    @State private var lyricsWide = false
    @State private var motion = TVRecordMotion()
    /// Where the records are between the songs, frame by frame (TVSlideMotion).
    @State private var slide = TVSlideMotion()
    @Namespace private var names

    /// The record's size on a screen of 1920 by 1080 points: a little over a third of its height, which leaves room
    /// for the title, the controls and the waveform.
    static let recordSize: CGFloat = 380
    /// The seek bar's width, and the widest that the title gets before it scrolls.
    static let waveWidth: CGFloat = 1400
    /// The enlarged lyrics, almost as large as the screen.
    static let wideLyrics = CGSize(width: 1640, height: 820)
    /// The back of the record: as tall as the record and wide enough for the songs' titles.
    static let sleeveWidth: CGFloat = 860

    var body: some View {
        let open = remote.section != nil
        // Clicks up and down step Key and Tempo in the row of controls while they have the focus. The record and the
        // waveform take no focus then, as while a row is open, or the same click would also move the focus to them.
        // A finger that rubs back and forth on the record keeps the focus there, or brings it back after its first stroke
        // moved it.
        let rubbing = TVRub.shared.rubbing
        let stepping = (focus == .key || focus == .tempo) && !leavingRow && !rubbing
        // The songs on the back of the record take the clicks and the swipes, so nothing else takes the focus.
        let tracks = remote.tracks
        let wide = lyricsWide
        VStack(spacing: 0) {
            RaisedCenter {
                VStack(spacing: 0) {
                    stage
                        .frame(width: wide ? Self.wideLyrics.width : Self.waveWidth, height: wide ? Self.wideLyrics.height : Self.recordSize)
                        // The record is centred in this row and as tall as it, which is all the backdrop needs: the
                        // row's centre and the smaller of its sides. The enlarged lyrics keep the record's size there,
                        // so the backdrop keeps its scale.
                        .background {
                            Color.clear
                                .frame(width: Self.waveWidth, height: Self.recordSize)
                                .anchorPreference(key: TVRecordFrame.self, value: .bounds) { $0 }
                        }
                        // As wide as the screen, so a click or a swipe to the side never moves the focus off the record.
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                        .focusable(!open && !stepping)
                        .focused($focus, equals: .record)
                        .focusEffectDisabled()
                    if !wide {
                        ZStack {
                            // The room of one title and one artist line, whatever shows in it, so the record and the
                            // title never move when a song changes: they dropped for a moment while the names changed.
                            SongNames(title: " ", artist: " ", titleFont: Theme.font(56, .heavy), artistFont: Theme.font(34, .semibold),
                                      tracking: -0.56, spacing: 6)
                                .hidden()
                            // The titles go with their records: the next song's title comes in with its record as the
                            // title that plays leaves with its own.
                            ForEach([-1, 1], id: \.self) { side in
                                // Always there, so a title that leaves moves with its record and fades, rather than
                                // staying where it was while it fades.
                                let t = CGFloat(side) - swap
                                if let other = neighbour(side).song {
                                    SongNames(title: other.title, artist: [other.artist, other.album].filter { !$0.isEmpty }.joined(separator: " · "),
                                              titleFont: Theme.font(56, .heavy), artistFont: Theme.font(34, .semibold), tracking: -0.56, spacing: 6,
                                              artistColour: Self.quietInk)
                                        .overBackdrop()
                                        .modifier(TVNamesPlace(t: t))
                                }
                            }
                            songNames(large: true)
                                .modifier(TVNamesPlace(t: -swap))
                        }
                        .frame(width: Self.waveWidth)
                        .padding(.top, 26)
                        // Its room is kept while nothing shows in it, so "Loading" or "Paused" never moves the record
                        // and the title.
                        ZStack {
                            Text(verbatim: " ").font(Theme.font(30, .semibold)).hidden()
                            TVStatusLine()
                        }
                        .padding(.top, 12)
                    }
                }
                // Room between the title and the glass of the controls, which would bend the title's edge.
                .padding(.bottom, wide ? 24 : 36)
            }
            TVControlStrip(remote: remote, focus: $focus, open: openSection, names: wide ? AnyView(songNames(large: false)) : nil)
                .environment(\.tvFocusLocked, tracks || rubbing)
                // The new song's key and tempo show at once. Under the fade of a new song, their digits rolled and the
                // row looked unsettled until they stopped.
                .transaction(value: player.song?.entry) { $0.animation = nil }
                .padding(.bottom, wide ? 28 : 48)
            TVWaveform(focused: focus == .waveform, thin: wide)
                .frame(width: wide ? Self.wideLyrics.width : Self.waveWidth)
                .frame(maxWidth: .infinity)
                .focusable(!open && !stepping && !tracks && !rubbing)
                .focused($focus, equals: .waveform)
                .focusEffectDisabled()
                .padding(.bottom, wide ? 24 : 10)
        }
        .preference(key: TVBackdropBlur.self, value: wide)
        .defaultFocus($focus, .record)
        .onChange(of: focus, initial: true) {
            remote.focus = focus
            leavingRow = false
            if focus == .record { recordFocused = .now }
            // Up from the controls to the lyrics enlarges them, and down to the waveform brings the seek bar back.
            if focus == .record, lyricsOnStage, !lyricsWide, !TVRub.shared.rubbing { setLyricsWide(true) }
            if focus == .waveform, lyricsWide { setLyricsWide(false) }
        }
        // The first stroke of a rub on the record may have moved the focus to the controls or the waveform.
        .onChange(of: rubbing) { _, rubbing in
            guard rubbing, focus != .record else { return }
            Task { @MainActor in
                // The record takes the focus once it can.
                try? await Task.sleep(for: .milliseconds(30))
                focus = .record
            }
        }
        .onChange(of: lyricsOnStage) { _, shown in
            if !shown, lyricsWide { setLyricsWide(false) }
            if !shown, remote.section == .timing { closeSection() }
        }
        .onExitCommand(perform: open ? closeSection : tracks ? { showTracks(false) } : wide ? leaveWideLyrics : nil)
        .onAppear { slide.entry = player.song?.entry }
        .onChange(of: player.song?.entry) { old, new in
            let way = player.takeStep(from: old)
            turnOn(from: old, slid: way != nil)
            if let way, !remote.tracks {
                // The records stay where they are and count from the new song. After Next, Previous or the end of a
                // song, its record comes in from the edge where it waited, and a record that a swipe brought to the
                // middle settles there.
                slide.shift(by: way, to: new)
            } else {
                slide.reset(to: new)
            }
            if remote.tracks { remote.track = player.listedIndex }
        }
        // The songs can't show without an album, or with the lyrics on the stage.
        .onChange(of: queueAlbum == nil || lyricsOnStage) { _, gone in
            if gone, remote.tracks { showTracks(false) }
        }
        .background {
            TVRemoteGestures(area: { remote.area }, press: { pressed($0, repeated: $1, $2) }, pan: panned)
        }
        .task { await mockFocus() }
        .task { await TVDepthBlur.compile() }
    }

    private var subtitle: String {
        [song.artist, song.album].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// The title and the artist: large under the record, and smaller in the row of controls under the enlarged lyrics.
    private func songNames(large: Bool) -> some View {
        SongNames(title: song.title, artist: subtitle, titleFont: Theme.font(large ? 56 : 40, .heavy),
                  artistFont: Theme.font(large ? 34 : 26, .semibold), tracking: large ? -0.56 : -0.4, spacing: large ? 6 : 2, artistColour: Self.quietInk)
            .overBackdrop()
            .matchedGeometryEffect(id: "names", in: names)
    }

    private func setLyricsWide(_ wide: Bool) {
        withAnimation(.spring(duration: 0.55, bounce: 0.08)) { lyricsWide = wide }
    }

    /// Back while the lyrics are enlarged: the usual layout, with the focus on Lyrics.
    private func leaveWideLyrics() {
        setLyricsWide(false)
        focus = .lyrics
    }

    /// The lyrics take the record's place while they show, as the lyrics face of the iPhone does. A swipe up turns the
    /// record over to the songs of its album, as on the iPhone.
    private var stage: some View {
        ZStack {
            if lyricsOnStage, let lyrics = player.lyrics {
                // Enlarged, the lyrics show more lines at the same size, and the lines around the sung one dim and blur
                // half as fast, so the extra lines can be read.
                TVLyrics(lyrics: lyrics, reach: lyricsWide ? 2 : 1)
                    .transition(.opacity)
            } else {
                ZStack {
                    let smear = TVDepthBlur.smear(speed: slide.speed)
                    // The songs before and after wait at the edges of the screen, and a swipe brings one to the middle.
                    if !remote.tracks {
                        ForEach([-1, 1], id: \.self) { side in
                            let neighbour = neighbour(side)
                            if neighbour.exists {
                                let t = CGFloat(side) - swap
                                TVNeighbourDisc(song: neighbour.song, current: song, size: Self.recordSize, side: side, distance: abs(t),
                                                smear: smear, cover: leftCover(neighbour.song),
                                                angle: neighbour.song.flatMap {
                                                    player.recordAngle(title: $0.title, artist: $0.artist, album: $0.album)
                                                } ?? 0)
                                    .modifier(TVDiscPlace(t: t))
                                    .transition(.opacity)
                            }
                        }
                    }
                    // Only the front goes out of focus: the songs on the back scroll in a UIKit view, which a shader
                    // can't draw, and they vanished under the blur even while it was off. Swipes don't move the
                    // records while the songs show.
                    // Away from the middle, the record shows its title along the grooves and dims as the records at the
                    // edges do, so it doesn't change when the next song plays and it becomes one of them.
                    let far = min(1, abs(swap))
                    let _ = slide.logDrawn(swap, entry: song.entry)
                    TVRecord(size: Self.recordSize, motion: motion)
                        .overlay {
                            if far > 0.01, !remote.tracks {
                                let toward = neighbour(swap > 0 ? 1 : -1).song
                                TVNeighbourDisc.names(title: song.title, artist: toward?.artist == song.artist ? nil : song.artist,
                                                      album: toward?.album == song.album ? nil : song.album, size: Self.recordSize,
                                                      side: swap > 0 ? -1 : 1)
                                    .opacity(far)
                            }
                        }
                        .modifier(TVDepthBlur(near: swap < 0 ? -1 : 1, radius: TVDepthBlur.farthest * far,
                                              smear: smear / (1 - (1 - Self.neighbourScale) * far)))
                        .opacity(1 - 0.12 * far)
                        .modifier(DiscFlip(progress: remote.tracks ? 1 : 0, back: sleeve))
                        .modifier(TVDiscPlace(t: -swap))
                }
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.35), value: player.lyricsShown && player.lyrics != nil)
    }

    /// The record that moves to the edge keeps the angle of its label, and the new song's record turns on from the angle
    /// that it showed at the edge, so no label jumps when the songs change places. A song that comes without a slide
    /// gets the label's angle as it is.
    private func turnOn(from old: String?, slid: Bool) {
        let angle = motion.degrees
        if let old, let left = player.leftBehind?.song, left.entry == old {
            player.keepRecordAngle(angle, title: left.title, artist: left.artist, album: left.album)
        }
        guard let song = player.song else { return }
        let shown = slid ? player.recordAngle(title: song.title, artist: song.artist, album: song.album) ?? 0 : angle
        motion.restart(at: shown)
    }

    /// The song before (−1) or after (1) the one that plays: from the TV's queue or the iPhone's list, or only whether
    /// there is one, from an iPhone that doesn't send its list.
    private func neighbour(_ side: Int) -> (exists: Bool, song: Song?) {
        let songs = player.listedSongs
        guard songs.isEmpty else {
            let index = player.listedIndex + side
            return songs.indices.contains(index) ? (true, songs[index]) : (false, nil)
        }
        let around = player.songsAround
        return (side > 0 ? around.hasNext : around.hasPrevious, nil)
    }

    /// The cover that the record of the song that played before showed, for its record at the edge.
    private func leftCover(_ song: Song?) -> UIImage? {
        guard let song, let left = player.leftBehind, left.song.title == song.title, left.song.artist == song.artist,
              left.song.album == song.album else { return nil }
        return left.cover
    }

    private var lyricsOnStage: Bool {
        player.lyricsShown && player.lyrics?.entry == song.entry
    }

    /// The album that plays, in the order that it plays, shuffled or not, or the list of the iPhone that plays the
    /// songs, with its name. Nil for a single song.
    private var queueAlbum: Album? {
        guard player.queue.isEmpty else {
            if let id = player.queuePresetID {
                // Numbered in the order of the queue: each song has the track number of its own album.
                let songs = player.queue.enumerated().map { i, song in
                    var song = song
                    song.trackNumber = i + 1
                    return song
                }
                return Album(id: id, title: library.presets.list[id]?.name ?? "", artist: "", songs: songs)
            }
            guard let id = player.queueAlbumID, var album = library.album(id: id) else { return nil }
            album.songs = player.queue
            return album
        }
        let songs = player.listedSongs
        guard songs.count > 1 else { return nil }
        return Album(id: "iphone-list", title: player.phoneQueue.title ?? song.album, artist: player.phoneQueue.artist ?? song.artist,
                     songs: songs)
    }

    /// The back of the record: the songs of its album, as the back of a cover shows them in the vinyl cabinet.
    @ViewBuilder private var sleeve: some View {
        if let album = queueAlbum {
            TVCoverBackContent(album: album, side: Self.recordSize, radius: (Self.recordSize * 0.09).rounded(), track: remote.track,
                               playingEntry: player.song?.entry, picture: player.cover, width: Self.sleeveWidth, header: false)
        }
    }

    // MARK: Songs

    private func showTracks(_ shown: Bool) {
        guard shown != remote.tracks, !shown || queueAlbum != nil && !lyricsOnStage else { return }
        if shown { remote.track = player.listedIndex }
        withAnimation(.spring(duration: 0.5, bounce: 0.12)) { remote.tracks = shown }
    }

    private func moveTrack(_ by: Int) {
        let count = player.listedSongs.count
        guard count > 0 else { return }
        remote.track = min(max(remote.track + by, 0), count - 1)
    }

    // MARK: Rows

    private func openSection(_ section: TVSection) {
        remote.section = section
        // The row's controls are on the screen before the focus moves to them.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            focus = section.first
        }
    }

    private func closeSection() {
        let opener = remote.section?.opener
        remote.section = nil
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            focus = opener
        }
    }

    // MARK: Siri Remote

    private func pressed(_ type: UIPress.PressType, repeated: Bool, _ area: TVRemoteGestureView.Area) {
        switch (area, type) {
        case (.record, .leftArrow), (.waveform, .leftArrow): player.skip(by: -10)
        case (.record, .rightArrow), (.waveform, .rightArrow): player.skip(by: 10)
        case (.record, .select), (.waveform, .select): player.togglePlay()
        case (.adjust, .upArrow): step(1, repeated: repeated)
        case (.adjust, .downArrow): step(-1, repeated: repeated)
        case (.tracks, .upArrow): moveTrack(-1)
        case (.tracks, .downArrow): moveTrack(1)
        case (.tracks, .select):
            player.playListed(at: remote.track)
            showTracks(false)
        default: break
        }
    }

    /// A click up or down on the key, the tempo or an instrument, and each repeat of a held click: a semitone, 5 BPM in
    /// the row of controls and 1% in the Tempo row, and a tenth of an instrument's volume.
    private func step(_ direction: Int, repeated: Bool) {
        switch remote.focus {
        case .key, .keyCircle:
            TVKeyControl.click(direction, repeated: repeated, player: player, remote: remote)
        case .tempo:
            player.stepTempo(bpm: direction)
        case .tempoValue:
            player.setSpeed(player.changes.speed + Double(direction) / 100)
        case .timing, .timingValue:
            player.moveLyrics(by: Double(direction) * LyricsShift.step)
        case let .stem(stem):
            player.setVolume(player.volume(of: stem) + Float(direction) / 10, of: stem)
        default:
            break
        }
    }

    private func panned(_ event: TVRemoteGestureView.Pan, _ area: TVRemoteGestureView.Area) {
        switch event {
        case let .moved(moved):
            // A swipe goes one way: sideways on the record and the waveform, up or down on a value.
            if swipe == nil {
                guard hypot(moved.x, moved.y) > 30 else { return }
                swipe = (abs(moved.x) > abs(moved.y), startValue, .now)
            }
            guard let swipe else { return }
            switch area {
            // A swipe to the side on the lyrics changes nothing: the song only changes with a swipe on the record.
            case .record where swipe.horizontal && !lyricsOnStage:
                if !slide.dragging { slide.begin() }
                slideRecord(moved.x)
            case .waveform where swipe.horizontal: player.scrub(.moved(moved.x))
            case .adjust where !swipe.horizontal && remote.section != nil: slide(-moved.y, from: swipe.from)
            // Key and Tempo in the row of controls take the clicks up and down, so the record and the waveform take no
            // focus then, and the focus engine has nowhere to move. A swipe up or down moves the focus there instead.
            case .adjust where !swipe.horizontal && remote.section == nil && abs(moved.y) > Self.leaveRow:
                leaveRow(up: moved.y < 0)
            default: break
            }
        case let .ended(moved, velocity):
            let horizontal = swipe?.horizontal == true
            // A rub that wasn't enough for a scratch changes nothing.
            let rubbed = TVRub.shared.rubbing
            let vertical = swipe?.horizontal == false && !rubbed
            let began = swipe?.began ?? .now
            swipe = nil
            remote.sliding = false
            switch area {
            case .record:
                let sideways = horizontal && !lyricsOnStage
                // The records also go back when the lyrics came up during the swipe.
                if sideways, !rubbed { releaseRecord(speed: velocity.x) } else if slide.dragging { slide.release(to: 0) }
                let settled = recordFocused < began.addingTimeInterval(-0.2)
                if vertical, settled, moved.y < -Self.turnSwipe || velocity.y < -Self.turnFlick { showTracks(true) }
            case .tracks:
                if vertical, moved.y > Self.turnSwipe || velocity.y > Self.turnFlick { showTracks(false) }
            case .waveform: player.scrub(horizontal ? .ended : .cancelled)
            default: break
            }
        case .cancelled:
            swipe = nil
            remote.sliding = false
            if area == .record, slide.dragging { slide.release(to: 0) }
            if area == .waveform { player.scrub(.cancelled) }
        }
    }

    /// How far a swipe up or down on Key or Tempo in the row of controls goes before the focus moves, in points of the
    /// touch surface.
    static let leaveRow: CGFloat = 110

    /// Moves the focus from Key or Tempo in the row of controls up to the record or down to the waveform, once a swipe.
    private func leaveRow(up: Bool) {
        guard !leavingRow, focus == .key || focus == .tempo || focus == .timing else { return }
        let target: TVFocus = up ? .record : .waveform
        guard up || !remote.tracks else { return }
        leavingRow = true
        Task { @MainActor in
            // The record or the waveform takes the focus once it can.
            try? await Task.sleep(for: .milliseconds(30))
            focus = target
            try? await Task.sleep(for: .milliseconds(500))
            leavingRow = false
        }
    }

    /// The value of the focused control when a swipe on it starts.
    private var startValue: Double {
        switch remote.focus {
        case .keyCircle: Double(player.changes.semitones)
        case .tempoValue: player.changes.speed
        case let .stem(stem): Double(player.volume(of: stem))
        default: 0
        }
    }

    /// A swipe up or down on a value slides it: a semitone every 160 points, 1% of tempo every 40, and the whole of an
    /// instrument's volume over 800, about the height of the touch surface.
    private func slide(_ up: CGFloat, from: Double) {
        switch remote.focus {
        case .keyCircle:
            player.setSemitones(Int(from) + Int((up / 160).rounded(.towardZero)))
        case .tempoValue:
            player.setSpeed(from + (Double(up) / 40).rounded(.towardZero) / 100)
        case let .stem(stem):
            remote.sliding = true
            player.setVolume(Float(from + Double(up) / 800), of: stem)
        default:
            break
        }
    }

    /// How far a swipe up or down goes on the touch surface, or how fast, to turn the record over or back.
    static let turnSwipe: CGFloat = 120
    static let turnFlick: CGFloat = 900

    /// The records of the songs before and after: smaller, with their middles this far to the sides of the screen's.
    static let neighbourScale: CGFloat = 0.75
    static let neighbourOffset: CGFloat = 900

    /// The records follow a sideways swipe: a swipe to the left brings the next song's record from the right edge to the
    /// middle, as a hand pulls it, and the record that plays moves away to the left. Towards a side without a song they
    /// only give a little.
    private func slideRecord(_ x: CGFloat) {
        slide.drag(x, next: player.songsAround.hasNext, previous: player.songsAround.hasPrevious)
    }

    /// Far enough, or flicked fast, a swipe ends with the next song's record (to the left) or the previous song's (to
    /// the right) in the middle, and that song plays as its record reaches the middle. Otherwise the records go back.
    /// Either way they keep the speed that they had when the finger lifted.
    private func releaseRecord(speed: CGFloat) {
        guard slide.dragging else { return }
        let at = slide.finger
        let forward = at > 0
        let available = forward ? player.songsAround.hasNext : player.songsAround.hasPrevious
        let flicked = forward ? speed < -1400 : speed > 1400
        guard available, abs(at) > 0.06, abs(at) > 0.4 || flicked else {
            slide.release(to: 0)
            return
        }
        let (player, slide) = (player, slide)
        let entry = player.song?.entry
        slide.release(to: forward ? 1 : -1) {
            // A record that a second swipe brings to the middle while the first one's song is on its way asks for no
            // other song.
            guard player.song?.entry == entry, player.pendingStep(from: entry) == nil else { return }
            let moved = forward ? player.nextSong() : player.previousSong(restart: false)
            if !moved { slide.release(to: 0) }
        }
        // The records go back if no song follows, as when an iPhone doesn't answer. A song that comes later still slides
        // in from the edge.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(6))
            guard slide.offset != 0, slide.entry == entry, player.song?.entry == entry else { return }
            slide.release(to: 0)
        }
    }

    /// Swipes on the record for a test, as the touch surface reports them 60 times a second: `steady` across half of
    /// it, `slow` across most of it, `flick` a short fast one, `stall` a flick that slows to a stop at the edge, `short`
    /// one that goes back, `pause` one that rests before the finger lifts, and `back` one that turns around halfway.
    private func mockSwipe(_ shape: String, sign: CGFloat) async {
        // (seconds, points, easing) for each stretch of the swipe, and the speed that the remote reports at the end.
        typealias Stretch = (seconds: Double, points: CGFloat, ease: (CGFloat) -> CGFloat)
        let smooth: (CGFloat) -> CGFloat = { $0 * $0 * (3 - 2 * $0) }
        let out: (CGFloat) -> CGFloat = { 1 - pow(1 - $0, 3) }
        let linear: (CGFloat) -> CGFloat = { $0 }
        let (stretches, speed): ([Stretch], CGFloat) = switch shape {
        case "slow": ([(0.8, 600, smooth)], 150)
        case "flick": ([(0.14, 350, linear)], 2600)
        case "stall": ([(0.12, 420, linear), (0.16, 50, out)], 3000)
        case "short": ([(0.3, 200, smooth)], 300)
        case "pause": ([(0.5, 520, smooth), (0.4, 0, linear)], 0)
        case "back": ([(0.4, 500, smooth), (0.3, -300, smooth)], -600)
        case "full": ([(0.7, 1100, smooth)], 900)
        default: ([(0.5, 600, linear)], 1200)
        }
        var x: CGFloat = 0
        slide.begin()
        for stretch in stretches {
            let frames = max(1, Int(stretch.seconds * 60))
            for frame in 1 ... frames {
                slideRecord(sign * (x + stretch.points * stretch.ease(CGFloat(frame) / CGFloat(frames))))
                try? await Task.sleep(for: .milliseconds(16))
            }
            x += stretch.points
        }
        releaseRecord(speed: sign * speed)
    }

    /// Where the records are for the song that shows. In the moment between another song starting and `slide` counting
    /// from it, the step that `TVPlayer` keeps for Now Playing says how far to count, so the records never jump.
    private var swap: CGFloat {
        guard player.song?.entry != slide.entry else { return slide.offset }
        guard !remote.tracks, let way = player.pendingStep(from: slide.entry) else { return 0 }
        return slide.offset - CGFloat(way)
    }

    // MARK: Mock

    /// `--mock-focus=<control>` (TVFocus(mock:)) focuses a control for screenshots, opening its row first,
    /// `--mock-sliding` shows a focused instrument as a swipe changes it, `--mock-swap=0.5` holds the records halfway to
    /// the next song (−0.5 to the previous), `--mock-swipe=left` swipes to the next song, `--mock-next` presses Next, `--mock-tracks` turns the record over to its
    /// songs, and `--mock-steps=up,up,down` clicks up or down on the focused control or the songs once a second, as the
    /// simulator takes no clicks without Simulator.app.
    private func mockFocus() async {
        guard TVPlayer.mock != nil || TVMockLibrary.enabled, let name = TVPlayer.argument("--mock-focus"), let target = TVFocus(mock: name) else { return }
        try? await Task.sleep(for: .milliseconds(400))
        if let section = target.section {
            remote.section = section
            try? await Task.sleep(for: .milliseconds(150))
        }
        focus = target
        if TVPlayer.argument("--mock-sliding") != nil { remote.sliding = true }
        if let swap = TVPlayer.argument("--mock-swap").flatMap(Double.init) {
            try? await Task.sleep(for: .seconds(1))
            slide.begin()
            slide.drag(-swap * TVSlideMotion.swipeLength, next: true, previous: true)
        }
        // A swipe that lasts half a second, 2 seconds after launch: up or down where the focus is, as the window's
        // recognizer reports it, or to the left or the right on the record.
        if let way = TVPlayer.argument("--mock-swipe"), way == "up" || way == "down" {
            try? await Task.sleep(for: .seconds(2))
            let area = remote.area, sign: CGFloat = way == "up" ? -1 : 1
            for step in 1...12 {
                panned(.moved(CGPoint(x: 0, y: sign * CGFloat(step) * 30)), area)
                try? await Task.sleep(for: .milliseconds(33))
            }
            panned(.ended(CGPoint(x: 0, y: sign * 360), velocity: CGPoint(x: 0, y: sign * 900)), area)
        } else if let way = TVPlayer.argument("--mock-swipe") {
            try? await Task.sleep(for: .seconds(2))
            let sign: CGFloat = way == "left" ? -1 : 1
            await mockSwipe(TVPlayer.argument("--mock-swipe-shape") ?? "steady", sign: sign)
        }
        // Next on the controls, 2 seconds after launch, and again with `--mock-next=2` every 2 seconds.
        if let times = TVPlayer.argument("--mock-next").map({ Int($0) ?? 1 }) {
            for _ in 0 ..< times {
                try? await Task.sleep(for: .seconds(2))
                player.nextSong()
            }
        }
        // `--mock-wide=3` enlarges the lyrics and shrinks them back every 2 seconds, 3 times.
        if let times = TVPlayer.argument("--mock-wide").flatMap({ Int($0) }) {
            for _ in 0 ..< times {
                try? await Task.sleep(for: .seconds(2))
                setLyricsWide(true)
                try? await Task.sleep(for: .seconds(2))
                setLyricsWide(false)
            }
        }
        if TVPlayer.argument("--mock-tracks") != nil {
            try? await Task.sleep(for: .seconds(2))
            showTracks(true)
        }
        for click in TVPlayer.argument("--mock-steps")?.split(separator: ",") ?? [] {
            try? await Task.sleep(for: .seconds(1))
            if remote.tracks { moveTrack(click == "up" ? -1 : 1) } else { step(click == "up" ? 1 : -1, repeated: false) }
        }
    }
}

/// The lyrics as the iPhone shows them, large enough to sing along from a sofa: the line sung now in honey and a little
/// larger, the lines around it dimmer and softer the further they are, scrolling with the song. Lyrics with estimated
/// times scroll by without a line marked as sung.
struct TVLyrics: View {
    @Environment(TVPlayer.self) private var player
    let lyrics: TVHandoff.Lyrics
    var fontSize: CGFloat = 60
    /// How many lines away from the sung one each step of dimming and blur takes.
    var reach = 1

    var body: some View {
        // Ten readings a second find the line that is sung within a tenth of a second of the music.
        TimelineView(.animation(minimumInterval: 0.1, paused: !player.playing)) { _ in
            let time = player.heardTime
            let focus = lyrics.lines.lastIndex { $0.time <= time }
            TVLyricLines(lines: lyrics.lines, focus: focus, marked: !lyrics.estimated, fontSize: fontSize, reach: reach)
        }
    }
}

private struct TVLyricLines: View {
    let lines: [LyricLine]
    /// The line that started last, which the lines scroll to.
    let focus: Int?
    /// The focused line is marked as sung, in honey.
    let marked: Bool
    let fontSize: CGFloat
    let reach: Int
    @State private var position = ScrollPosition(idType: Int.self)
    /// The current line sits a little above the middle, so more of the lines to come show under it.
    static let anchor = UnitPoint(x: 0.5, y: 0.4)

    /// The distance from the sung line that sets a line's dimming and blur: the lines next to it stay one line away, and
    /// the rest come `reach` times closer.
    static func look(_ distance: Int, reach: Int) -> Int {
        guard reach > 1, distance != 0 else { return distance }
        let steps = max(1, (abs(distance) + reach - 1) / reach)
        return distance > 0 ? steps : -steps
    }

    var body: some View {
        GeometryReader { box in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(lines.indices, id: \.self) { i in
                        let distance = Self.look(focus.map { i - $0 } ?? 1, reach: reach)
                        let sung = marked && i == focus
                        Text(lines[i].text)
                            .font(Theme.font(fontSize, .heavy))
                            .foregroundStyle(sung ? Theme.honeyText : Theme.ink.opacity(1 - (1 - LyricsLook.opacity(distance)) * 0.75))
                            .overBackdrop()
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

/// Where a record sits for its distance `t` from the middle, in records: in the middle at 0, and smaller at the edge of
/// the screen at 1 or −1, as on a farther plane. Each record goes out of focus itself (TVDepthBlur), from its far edge.
private struct TVDiscPlace: ViewModifier {
    let t: CGFloat

    func body(content: Content) -> some View {
        let far = min(1, abs(t))
        let beyond = min(1, max(0, abs(t) - 1))
        content
            .scaleEffect(1 - (1 - TVNowPlaying.neighbourScale) * far)
            .offset(x: t * TVNowPlaying.neighbourOffset)
            .opacity(1 - beyond)
            .zIndex(Double(1 - far))
    }
}

/// A record on a farther plane than the one in the middle, as a camera's depth of field shows it (TVDepthBlur.metal):
/// sharp at the edge that faces the middle of the screen, and more out of focus towards the far edge, with the round
/// blur of a lens. The layout stays the same.
struct TVDepthBlur: ViewModifier {
    /// The edge that stays sharp: −1 the left, 1 the right.
    let near: CGFloat
    /// The radius of the blur at the far edge, in points.
    let radius: CGFloat
    /// The share of the record's width, from the sharp edge, that stays in focus: the start of the title along the
    /// grooves on that side, whose letters soften as they go over the top toward the far edge.
    var focus: CGFloat = 0.3
    /// The length of the motion blur while the records slide, in points of the record before it is scaled.
    var smear: CGFloat = 0

    /// The blur's radius at the far edge of a record at the edge of the screen.
    static let farthest: CGFloat = 20
    /// The longest motion blur, in points.
    static let longestSmear: CGFloat = 28
    /// Room around the record for the blur to spread into, so that the far edge doesn't end in a cut.
    private static let room: CGFloat = farthest + longestSmear / 2 + 2

    /// The motion blur for records that slide at `speed` records a second: the path that they move along while a
    /// camera's shutter is open for a 120th of a second, without the first few points, so that a slow swipe stays sharp.
    static func smear(speed: CGFloat) -> CGFloat {
        min(longestSmear, max(0, abs(speed) * TVNowPlaying.neighbourOffset / 120 - 6))
    }

    func body(content: Content) -> some View {
        let (near, radius, focus, smear) = (near, radius, focus, min(Self.longestSmear, smear))
        content
            .padding(Self.room)
            .visualEffect { content, proxy in
                content.layerEffect(
                    ShaderLibrary.tvDepthBlur(.float2(proxy.size), .float(Self.room), .float(near), .float(radius), .float(focus),
                                              .float(smear)),
                    // With no offset, SwiftUI drew the effect only inside the frame of each shape in the record, and the
                    // blur ended in straight cuts: at the record's edge, and around the label's square.
                    maxSampleOffset: CGSize(width: Self.room, height: Self.room),
                    isEnabled: radius > 0.4 || smear > 0.5
                )
            }
            .padding(-Self.room)
    }

    /// The shader is compiled before the first record needs it, which would otherwise stall that frame.
    static func compile() async {
        try? await ShaderLibrary.tvDepthBlur(.float2(1, 1), .float(0), .float(1), .float(1), .float(0.5), .float(0))
            .compile(as: .layerEffect)
    }
}

/// Where a song's title and artist sit under the records for the distance `t` of its record from the middle: under it,
/// fading as it moves away, so that only one title can be read at a time.
private struct TVNamesPlace: ViewModifier {
    let t: CGFloat

    func body(content: Content) -> some View {
        content
            .offset(x: t * 620)
            .opacity(Double(max(0, 1 - abs(t) * 1.5)))
    }
}

/// The record of the song before or after the one that plays, waiting at the edge of the screen: out of focus from its
/// far edge, with its title along the grooves on the side that faces the middle, and its artist and album under the
/// title when they differ from the song that plays. The title is part of the record, so it goes out of focus with it.
/// A record without a song is one that an iPhone has and the TV doesn't know yet.
struct TVNeighbourDisc: View {
    let song: Song?
    let current: TVHandoff.Song
    let size: CGFloat
    /// −1 on the left, where the right half of the record shows, and 1 on the right.
    let side: Int
    /// How far the record is from the middle: 1 at the edge, 0 in the middle.
    let distance: CGFloat
    /// The motion blur of the sliding records, in points on the screen.
    var smear: CGFloat = 0
    /// The cover that the record showed while its song played, when it is the song that played before.
    var cover: UIImage?
    /// The angle of the label: the one that it had when its song stopped, or 0.
    var angle: Double = 0
    @Environment(\.covers) private var covers
    @State private var image: UIImage?

    var body: some View {
        let far = min(1, distance)
        ZStack {
            ZStack {
                Vinyl(size: size)
                RecordLabel(image: cover ?? image ?? song.flatMap { covers?.artwork.cachedThumbnail($0) }, size: size * 0.54, state: .playing)
                    .rotationEffect(.degrees(angle))
                RecordSpindle(side: size * 0.03)
                RecordSheen()
            }
            .frame(width: size, height: size)
            if let song {
                Self.names(title: song.title, artist: song.artist == current.artist ? nil : song.artist,
                           album: song.album == current.album ? nil : song.album, size: size, side: side)
                    .opacity(far)
            }
        }
        .frame(width: size, height: size)
        .modifier(TVDepthBlur(near: side > 0 ? -1 : 1, radius: TVDepthBlur.farthest * far,
                              smear: smear / (1 - (1 - TVNowPlaying.neighbourScale) * far)))
        .opacity(1 - 0.12 * far)
        .task(id: song?.id) {
            image = nil
            guard let song, let artwork = covers?.artwork else { return }
            image = await artwork.thumbnail(for: song)
        }
        .accessibilityHidden(true)
    }

    /// The degrees from the top to the middle of the titles' arc, toward the near side, and the share of the half circle
    /// that the arc covers. The record at the edge of the screen shows the grooves up to about 30° past its top.
    static let arcCentre = 40.0
    static let arcSpan: CGFloat = 150 / 180

    /// The title along the grooves, with the artist and the album under it when they are given: on an arc from a little
    /// below the middle of the side that faces the middle of the screen (`side`), up over the top, where the letters
    /// stand upright, to just past the edge of the screen. The record in the middle shows them too while a swipe moves
    /// it away, so they are already there when it becomes the record at the edge.
    static func names(title: String, artist: String?, album: String?, size: CGFloat, side: Int) -> some View {
        let other = [artist, album].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return ZStack {
            // The title may cover 150° of the grooves, smaller if it must, before it is cut: from 25° below the middle
            // of the near side to 35° past the top, a little beyond the edge of the screen, where the blur softens its
            // last letters. On 86% of the half circle at full size, "Let the Good Times Roll" was cut after "Times R".
            ArcText(text: title, radius: size * 0.42, size: 34, weight: .bold, tracking: 2, top: true, color: .white.opacity(0.95),
                    span: arcSpan, minimumScale: 0.7)
            if !other.isEmpty {
                ArcText(text: other, radius: size * 0.33, size: 25, weight: .semibold, tracking: 1.5, top: true, color: .white.opacity(0.65),
                        span: arcSpan, minimumScale: 0.7)
            }
        }
        .shadow(color: .black.opacity(0.6), radius: 6)
        .rotationEffect(.degrees(side > 0 ? -arcCentre : arcCentre))
    }
}

/// The record of the iPhone's player face, with the cover as its label. It turns while the song is heard, faster or
/// slower with the tempo, the other way through the loud parts of the song (TVRecordMotion), and keeps its angle
/// through a pause, with the play glyph over the label.
struct TVRecord: View {
    /// The TV's record turns at half the iPhone's speed, once every 14 seconds: a big screen across a room makes the
    /// same turn look twice as busy.
    static let spinRate = 0.5

    @Environment(TVPlayer.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let size: CGFloat
    /// Kept by Now Playing, which starts it again for each song (`TVNowPlaying.turnOn(from:slid:)`).
    let motion: TVRecordMotion

    var body: some View {
        let turning = player.playing && !reduceMotion
        // Still while it loads, without the paused look, since the song is about to play.
        let stopped = player.phase == .ready && (player.paused || player.ended)
        ZStack {
            Vinyl(size: size)
            // Only the label turns: the grooves are circles and the light stays where it is.
            TimelineView(.animation(paused: !turning)) { context in
                RecordLabel(image: player.cover, size: size * 0.54, state: stopped ? .paused : .playing)
                    .rotationEffect(.degrees(motion.angle(
                        at: context.date, turning: turning, even: 360 / 7 * player.speed * Self.spinRate, rate: player.speed,
                        position: player.heardTime, lifts: player.lifts
                    )))
            }
            RecordSpindle(side: size * 0.03)
            RecordSheen()
            RecordGlyph(playing: false, shown: stopped, size: size)
                .animation(.easeOut(duration: 0.2), value: stopped)
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(player.song?.title ?? ""))
    }
}

/// What the TV does when it isn't just playing: a dot and a few words, red for a failure. A status of work in progress
/// shows only when the work takes a while, so a quick load doesn't flash its words. It comes in quickly and goes away
/// slowly, keeping its words while it fades.
struct TVStatusLine: View {
    @Environment(TVPlayer.self) private var player
    /// The status on screen, which stays while it fades out.
    @State private var shown: Status?
    @State private var visible = false

    struct Status {
        /// Which status it is, and with its percent, when its words change.
        let kind: String
        var id: String
        let text: LocalizedStringKey
        var failed = false
        /// A status of work in progress, which waits before it shows.
        var waits = false
    }

    /// How long work goes on before its status shows, and how long a status takes to come in and to go away.
    static let wait: Duration = .milliseconds(600)
    static let fadeIn = 0.15
    static let fadeOut = 0.6

    var body: some View {
        let current = status
        ZStack {
            if let shown {
                HStack(spacing: 14) {
                    Circle()
                        .fill(shown.failed ? Theme.failed : Theme.muted)
                        .frame(width: 14, height: 14)
                    Text(shown.text)
                        .font(Theme.font(30, .semibold))
                        .foregroundStyle(shown.failed ? Theme.failedText : TVNowPlaying.quietInk)
                }
                .overBackdrop()
            }
        }
        .opacity(visible ? 1 : 0)
        .accessibilityHidden(!visible)
        .task(id: current?.kind) {
            guard let current else {
                withAnimation(.easeIn(duration: Self.fadeOut)) { visible = false }
                return
            }
            if current.waits, !visible {
                try? await Task.sleep(for: Self.wait)
                guard !Task.isCancelled else { return }
            }
            shown = status ?? current
            withAnimation(.easeOut(duration: Self.fadeIn)) { visible = true }
        }
        // A percent that changes while the status shows.
        .onChange(of: current?.id) {
            guard visible, let current, current.kind == shown?.kind else { return }
            shown = current
        }
    }

    private var status: Status? {
        let mac = player.macName ?? "Mac"
        switch player.phase {
        case .waiting: return nil
        case .connecting: return Status(kind: "connecting", id: "connecting", text: "Connecting to \(mac)", waits: true)
        case .loading:
            guard let loaded = player.loaded, loaded < 1 else { return Status(kind: "loading", id: "loading", text: "Loading", waits: true) }
            let percent = Int((loaded * 100).rounded(.down))
            return Status(kind: "loading", id: "loading \(percent)", text: "Loading \(percent)%", waits: true)
        case .ready:
            if player.stemsFailed { return Status(kind: "stems failed", id: "stems failed", text: "Couldn't separate instruments", failed: true) }
            if let separating = player.separating {
                let percent = Int((separating * 100).rounded(.down))
                return Status(kind: "separating", id: "separating \(percent)", text: "Separating instruments \(percent)%", waits: true)
            }
            if player.lyricsShown, player.lyricsLookup == .loading {
                return Status(kind: "lyrics", id: "lyrics", text: "Loading lyrics", waits: true)
            }
            if player.lyricsShown, player.lyricsLookup == .unavailable {
                return Status(kind: "no lyrics", id: "no lyrics", text: "Lyrics unavailable")
            }
            return player.paused && !player.ended ? Status(kind: "paused", id: "paused", text: "Paused") : nil
        case .failed(.macUnreachable): return Status(kind: "unreachable", id: "unreachable", text: "\(mac) not reachable", failed: true)
        case .failed(.unplayable): return Status(kind: "unplayable", id: "unplayable", text: "Couldn't play the song", failed: true)
        }
    }
}

/// The song's waveform as the seek bar, drawn as the iPhone draws it (WaveBars): the played part in the bright colour,
/// the playhead with its light that moves with the music, and the loop's band. While it is focused, a swipe on the
/// Siri Remote moves the playhead to the moment that it points at, and the song goes there once the finger lifts.
struct TVWaveform: View {
    @Environment(TVPlayer.self) private var player
    /// The Siri Remote's focus is on the waveform: the playhead is wider and the times are brighter.
    var focused = false
    /// A thin line of the waveform without the times, under the enlarged lyrics.
    var thin = false
    @Environment(\.displayScale) private var scale
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The bars on screen, which morph from one song's waveform into the next one's.
    @State private var morph = TVWaveMorph()
    @State private var morphing = false

    static let height: CGFloat = 110
    static let thinHeight: CGFloat = 22

    var body: some View {
        let scrubbing = player.scrubPosition != nil
        // About 30 frames a second while the song plays or the bars morph, for the light around the playhead, and a
        // few with Reduce Motion, which keeps the light still.
        TimelineView(.animation(minimumInterval: reduceMotion ? 1.0 / 12 : 1.0 / 30, paused: !player.playing && !scrubbing && !morphing)) { context in
            let duration = max(0, player.duration)
            let position = min(player.scrubPosition ?? player.heardTime, duration > 0 ? duration : .infinity)
            VStack(spacing: 16) {
                GeometryReader { box in
                    ZStack(alignment: .topLeading) {
                        bars(size: box.size, position: position, duration: duration, at: context.date)
                        if duration > 0 {
                            let width: CGFloat = focused ? 8 : 4
                            Capsule()
                                .fill(Theme.ink)
                                .frame(width: width, height: box.size.height + (focused ? 28 : thin ? 8 : 12))
                                .offset(x: CGFloat(position / duration) * box.size.width - width / 2, y: focused ? -14 : thin ? -4 : -6)
                                .shadow(color: .black.opacity(focused ? 0.4 : 0), radius: 10)
                        }
                    }
                }
                .frame(height: thin ? Self.thinHeight : Self.height)
                if !thin {
                    HStack(alignment: .firstTextBaseline) {
                        Text(Self.time(position))
                        Spacer()
                        // The loop between the times, as under the iPhone's waveform.
                        if let loop = player.changes.loopRange {
                            Text("\(Self.time(loop.lowerBound)) to \(Self.time(loop.upperBound))")
                                .font(Theme.font(28, .bold))
                                .foregroundStyle(Theme.honeyText)
                        }
                        Spacer()
                        Text("-" + Self.time(max(0, duration - position)))
                    }
                    .font(Theme.font(28, .semibold))
                    .monospacedDigit()
                    .foregroundStyle(scrubbing || focused ? Theme.ink : TVNowPlaying.quietInk)
                    .overBackdrop()
                    .transition(.opacity)
                }
            }
        }
        .animation(.snappy(duration: 0.2), value: focused)
        .onChange(of: player.wave, initial: true) { showWave() }
        .onChange(of: player.duration) { showWave() }
        .task(id: player.song?.entry) {
            // A song whose waveform doesn't come: its bars flatten out instead of keeping the last song's.
            try? await Task.sleep(for: .seconds(TVWaveMorph.patience))
            guard !Task.isCancelled, player.wave == nil else { return }
            morph.show([], duration: 0, at: .now)
            animateMorph()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Position")
        .accessibilityValue("\(Self.time(player.position)) of \(Self.time(player.duration))")
    }

    /// The song's waveform arrived, or its length: the bars morph into it, or show it at once for the first song.
    private func showWave() {
        guard let wave = player.wave, player.duration > 0 else { return }
        morph.show(wave, duration: player.duration, at: .now)
        animateMorph()
    }

    private func animateMorph() {
        guard morph.moving(at: .now) else { return }
        morphing = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(TVWaveMorph.length + 0.1))
            if !morph.moving(at: .now) { morphing = false }
        }
    }

    private func bars(size: CGSize, position: Double, duration: Double, at date: Date) -> some View {
        let style = WaveStyle.current
        let pitch = style.pitch(scale: scale)
        let grid = morph.columns(width: size.width, pitch: pitch, at: date)
        let xOf = { (t: Double) in Float(t / max(0.001, duration) * size.width) }
        let head: Float = duration > 0 ? xOf(position) : -1000
        var marks = SIMD4<Float>(head, 0, 0, 0)
        if let loop = player.changes.loopRange {
            marks = SIMD4(head, xOf(loop.lowerBound), xOf(loop.upperBound), 1)
        } else if let start = player.loopStart {
            // The loop has a start and no end yet: it covers what the playhead went through since, in honey from the
            // first moment, as on the iPhone.
            marks = SIMD4(head, xOf(min(start, position)), xOf(max(start, position)), 2)
        }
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

/// Now Playing enlarged the lyrics, and the backdrop behind them is frosted.
struct TVBackdropBlur: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}
