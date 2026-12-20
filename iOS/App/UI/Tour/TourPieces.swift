import SwiftUI

// The working pieces of the tour's cards. The key ring, the record, Tempo, Instruments and the lyrics are the player's
// own views on the demo's model. The gestures and the albums are the player's record and track list and the vinyl
// cabinet on made-up albums (TourShelf), and the recording is a small stand-in that answers the same taps as the
// recording screen.

/// The first card: the record in the ring of keys. A tap on it plays the song, which starts on the next card, so the tap
/// turns to it as Next does. The ring's keys don't answer here.
struct TourWelcomePiece: View {
    let demo: TourDemo
    let room: CGSize
    let play: () -> Void

    var body: some View {
        let size = min(room.width - 72, room.height - 24, 360)
        Disc(ui: demo.ui, size: size)
            .allowsHitTesting(false)
            .contentShape(.circle)
            .onTapGesture { play() }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Play")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { play() }
            .accessibilityIdentifier("tour-welcome-record")
            .frame(width: room.width, height: room.height)
    }
}

/// The ring of keys around the record, with Key down, the key that plays and Key up under it, as under the player's
/// title. The row stays fully shown here, since it is half of what the card is about.
struct TourKeyPiece: View {
    let demo: TourDemo
    let room: CGSize

    var body: some View {
        let size = min(room.width - 48, room.height - 82, 380)
        VStack(spacing: 18) {
            Disc(ui: demo.ui, size: size)
            KeyStepRow(ui: demo.ui, quiet: false)
                .frame(width: min(room.width - 32, 336), height: SingGlyph.size)
        }
        .frame(width: room.width, height: room.height)
    }
}

/// The record over the player's Tempo section, which slows the record down with the song.
struct TourTempoPiece: View {
    let demo: TourDemo
    let room: CGSize

    var body: some View {
        let record = min(220, room.height * 0.48, room.width * 0.55)
        VStack(spacing: 26) {
            TourRecord(image: demo.cover, size: record, spin: demo.ui.spin, turning: demo.player.isPlaying)
            TempoSection()
                .padding(16)
                .frame(width: min(room.width - 40, 380))
                .tourGlass()
        }
        .frame(width: room.width, height: room.height)
    }
}

/// The record over the player's Instruments section.
struct TourInstrumentsPiece: View {
    let demo: TourDemo
    let room: CGSize

    var body: some View {
        let record = min(220, room.height * 0.48, room.width * 0.55)
        VStack(spacing: 26) {
            TourRecord(image: demo.cover, size: record, spin: demo.ui.spin, turning: demo.player.isPlaying)
            InstrumentsSection(ui: demo.ui)
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
                .frame(width: min(room.width - 32, 400))
                .tourGlass()
        }
        .frame(width: room.width, height: room.height)
    }
}

/// The record in the ring, where a slide down brings the lyrics onto the disc, a pinch on them zooms into the full
/// screen lyrics over the card, and a slide up from under them hides them, as on the player. The rows under it show
/// one gesture at a time, and each one ticks once it was made.
struct TourLyricsPiece: View {
    let demo: TourDemo
    let room: CGSize
    @Environment(\.tourPageShown) private var shown
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Move: Int, CaseIterable {
        case show, full, close, hide

        var gesture: LocalizedStringKey {
            switch self {
            case .show: "Slide down on the record"
            case .full: "Pinch (zoom in)"
            case .close: "Pinch (zoom out)"
            case .hide: "Slide up from below the lyrics"
            }
        }

        var result: LocalizedStringKey {
            switch self {
            case .show: "Show the lyrics"
            case .full: "Show fullscreen lyrics"
            case .close: "Close fullscreen lyrics"
            case .hide: "Hide the lyrics"
            }
        }
    }

    /// The height of the rows once all four show, kept free from the start, so the disc stays still as they come in.
    private static let rowsHeight = TourChecklist.height(Move.allCases.count)

    var body: some View {
        let ui = demo.ui
        let full = ui.lyricsFull && demo.model.discFace == .lyrics
        // The full screen lyrics cover the room above the rows, so the rows stay in sight while they are open. The rows
        // already done step aside then, and the row left sits at the bottom, so the lyrics take most of the card.
        let rowsHeight = full ? TourChecklist.height(1) : Self.rowsHeight
        let lyrics = CGSize(width: room.width, height: max(180, room.height - rowsHeight - 12))
        // The record keeps its size from the room that it has with all the rows.
        let size = min(room.width - 48, max(180, room.height - Self.rowsHeight - 12) - 16, 380)
        VStack(spacing: 12) {
            LyricsZoom(ui: ui, progress: ui.zoomHold ?? (full ? 1 : 0),
                       pinch: ui.pinch,
                       disc: Disc(ui: ui, size: size).frame(width: lyrics.width, height: lyrics.height),
                       full: FullLyrics(ui: ui))
                .frame(width: lyrics.width, height: lyrics.height)
            TourChecklist(rows: Move.allCases.map { TourChecklist.Row(id: "\($0)", gesture: $0.gesture, result: $0.result) },
                          progress: demo.lyricsRows, identifier: "tour-lyrics", width: min(room.width - 40, 360), hidesDone: full)
                .frame(height: rowsHeight, alignment: .top)
        }
        .frame(width: room.width, height: room.height)
        .animation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.4, bounce: 0), value: full)
        // The tour turns the disc back to the record whenever the cards change, which happens while this card isn't
        // shown, so only the person's gestures tick the rows.
        .onChange(of: demo.model.discFace) { old, face in
            guard shown else { return }
            if face == .lyrics { tick(.show) } else if old == .lyrics, face == .record, !ui.lyricsFull { tick(.hide) }
        }
        .onChange(of: ui.lyricsFull) { _, full in
            guard shown else { return }
            tick(full ? .full : .close)
        }
    }

    private func tick(_ move: Move) {
        demo.lyricsRows.tick(move.rawValue, reduceMotion: reduceMotion)
    }
}

// MARK: Record

/// A record with the cover as its label, as the player draws it, without the player's gestures. It stands still on a
/// card that isn't shown.
struct TourRecord: View {
    let image: UIImage?
    let size: CGFloat
    var spin = RecordSpin()
    var turning = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.pageCovered) private var covered

    var body: some View {
        // The face is built outside the timeline, so each frame only turns it, and SwiftUI keeps the grooves that it
        // drew as long as the size and the cover stay the same.
        let face = TourRecordFace(image: image, size: size)
        let turning = turning && !covered
        TimelineView(.animation(paused: !turning || reduceMotion)) { context in
            face.rotationEffect(.degrees(spin.angle(at: turning ? context.date : .now)))
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        .overlay(Circle().strokeBorder(.white.opacity(0.05), lineWidth: 2))
        .shadow(color: Theme.shadow, radius: 14, y: 10)
        .background {
            // The cover's colours behind the record, as the player's glow.
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: size * 1.2, height: size * 1.2)
                    .clipShape(.circle)
                    .blur(radius: size * 0.18)
                    .saturation(1.5)
                    .opacity(0.6)
            }
        }
        .accessibilityHidden(true)
    }
}

/// The vinyl, its grooves and the cover in the middle of the tour's record, which stay the same while it turns.
private struct TourRecordFace: View {
    let image: UIImage?
    let size: CGFloat

    var body: some View {
        ZStack {
            Canvas { context, box in
                let center = CGPoint(x: box.width / 2, y: box.height / 2)
                context.fill(Path(ellipseIn: CGRect(origin: .zero, size: box)), with: .color(Theme.vinyl))
                var grooves = Path()
                var r: CGFloat = 2
                while r < box.width / 2 - 0.4 {
                    grooves.addEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
                    r += 2.4
                }
                context.stroke(grooves, with: .color(Theme.groove), lineWidth: 0.8)
            }
            Group {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Theme.groove
                }
            }
            .frame(width: size * 0.54, height: size * 0.54)
            .clipShape(.circle)
            Circle()
                .fill(Color(white: 0.95))
                .frame(width: 8, height: 8)
        }
        .frame(width: size, height: size)
    }
}

// MARK: Gestures

/// The player's record and track list on the tour's song, which plays on from the card before: a slide left skips to
/// the next song of its album, a slide up turns the disc over to the album's tracks, and a slide down on the list's
/// heading turns it back. The rows under it show one gesture at a time, and each one ticks once it was made.
struct TourGesturesPiece: View {
    let demo: TourDemo
    let room: CGSize
    @Environment(\.tourPageShown) private var shown
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Move: Int, CaseIterable {
        case next, list, close

        var gesture: LocalizedStringKey {
            switch self {
            case .next: "Slide the record left"
            case .list: "Flip the record up"
            case .close: "Slide down on list header"
            }
        }

        var result: LocalizedStringKey {
            switch self {
            case .next: "Skip to next song"
            case .list: "Show the tracks"
            case .close: "Hide the tracks"
            }
        }
    }

    /// The height of the rows once all three show, kept free from the start, so the disc stays still as they come in.
    private static let rowsHeight = TourChecklist.height(Move.allCases.count)
    /// The title and the artist under the disc, as the player shows them.
    private static let titleHeight: CGFloat = 56

    var body: some View {
        let model = demo.model
        let ui = demo.gesturesUI
        let size = max(150, min(room.width - 48, room.height - Self.rowsHeight - Self.titleHeight - 32, 380))
        VStack(spacing: 0) {
            Disc(ui: ui, size: size)
                .overlay { TourGestureHint(demo: demo, size: size * Disc.record) }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("tour-gesture-record")
            SongTitle(ui: ui, place: .below)
                .frame(width: min(room.width - 40, 360), height: Self.titleHeight)
                .padding(.top, 6)
            rows
                .frame(height: Self.rowsHeight, alignment: .top)
                .padding(.top, 12)
        }
        .frame(width: room.width, height: room.height)
        .environment(model).environment(\.covers, model)
        .onChange(of: room.width, initial: true) { ui.reach = room.width / 2 }
        .onChange(of: model.player.isPlaying, initial: true) { demo.spin() }
        .onChange(of: model.player.speed) { demo.spin() }
        .onChange(of: model.player.song?.id) { old, new in
            ui.songChanged()
            // The song after it on the album: a slide left, a double tap on the right of the record, or its Next song
            // action.
            if shown, demo.isNext(new, after: old) { tick(.next) }
        }
        .onChange(of: model.discFace) { old, face in
            guard shown else { return }
            if face == .tracks { tick(.list) } else if old == .tracks, face == .record { tick(.close) }
        }
    }

    private var rows: some View {
        TourChecklist(rows: Move.allCases.map { TourChecklist.Row(id: "\($0)", gesture: $0.gesture, result: $0.result) },
                      progress: demo.gestureRows, identifier: "tour-gesture", width: min(room.width - 40, 360))
    }

    private func tick(_ move: Move) {
        demo.gestureRows.tick(move.rawValue, reduceMotion: reduceMotion)
    }
}

/// The fingertip over the record for the gesture that the rows ask for, while nothing else moves the record. The list's
/// heading has none, since the list is all that shows then.
private struct TourGestureHint: View {
    let demo: TourDemo
    let size: CGFloat
    @Environment(\.tourPageShown) private var shown
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let ui = demo.gesturesUI
        let still = ui.flight == nil && !ui.recordRaised && demo.model.discFace == .record
        ZStack {
            if shown, !reduceMotion, still, let move = TourGesturesPiece.Move(rawValue: demo.gestureRows.done), move != .close {
                TourFingerHint(move: move, size: size)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: still)
        .allowsHitTesting(false)
    }
}

/// A fingertip that slides over the record the way the next gesture goes, again and again.
private struct TourFingerHint: View {
    let move: TourGesturesPiece.Move
    let size: CGFloat

    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.8) / 1.8
            let travel = min(1, t / 0.7)
            let eased = 1 - pow(1 - travel, 3)
            let fade = t < 0.1 ? t / 0.1 : t > 0.7 ? max(0, 1 - (t - 0.7) / 0.2) : 1
            let distance = size * 0.3
            Circle()
                .fill(.white.opacity(0.85))
                .frame(width: 34, height: 34)
                .shadow(color: .black.opacity(0.3), radius: 6, y: 2)
                .offset(x: move == .next ? size * 0.15 - eased * distance : 0,
                        y: move == .list ? size * 0.15 - eased * distance : 0)
                .opacity(fade * 0.8)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: Albums

/// The app's vinyl cabinet on the made-up albums: a slide up or down riffles through them, a swipe sideways on the front
/// cover turns it over to its tracks, and a tap plays it. The album plays on the shelf's silent model, so a play glyph
/// over the cover shows the tap instead of the player that the app turns to.
struct TourAlbumsPiece: View {
    let shelf: TourShelf
    let room: CGSize
    /// The play glyph that shows after a tap, by the count of taps, so that each one shows it again.
    @State private var played: Int?
    @State private var plays = 0

    var body: some View {
        ZStack {
            if shelf.covered {
                SongsSleeveFlow(albums: shelf.albums, state: shelf.state, edgeBlur: false, motion: .scroll)
                    .transition(.opacity)
            }
        }
        .frame(width: room.width, height: room.height)
        // The stacks fade out toward the card's top and bottom, which aren't the screen's edges that the app blurs.
        .mask {
            LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: 0.12),
                .init(color: .black, location: 0.88),
                .init(color: .clear, location: 1),
            ], startPoint: .top, endPoint: .bottom)
        }
        .overlay { playGlyph }
        .environment(shelf.model).environment(\.covers, shelf.model)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tour-albums")
        .task { await shelf.prepare() }
        .onChange(of: shelf.model.face) { _, face in
            // A tap that plays an album, or a song on its back, turns the app's songs face to the player.
            guard face == .player else { return }
            shelf.model.face = .songs
            showPlayed()
        }
        .onChange(of: shelf.state.expandedAlbumID) { _, id in
            // A long press opens the album's songs in a sheet of the songs face, which the tour doesn't have.
            if id != nil { shelf.state.expandedAlbumID = nil }
        }
    }

    private var playGlyph: some View {
        let side = max(64, min(96, min(room.width - 24, room.height * 0.62) * 0.3))
        return ZStack {
            if let played {
                Image(systemName: "play.fill")
                    .font(.system(size: side * 0.4, weight: .bold))
                    .foregroundStyle(.white)
                    .offset(x: side * 0.03)
                    .frame(width: side, height: side)
                    .background(.black.opacity(0.4), in: .circle)
                    .id(played)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func showPlayed() {
        Haptics.tap()
        plays += 1
        let id = plays
        withAnimation(.snappy(duration: 0.25)) { played = id }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.1))
            if played == id { withAnimation(.easeOut(duration: 0.3)) { played = nil } }
        }
    }
}

// MARK: Recording

/// The record button: a tap starts a made-up recording with its time and levels, and a second tap stops it, with the
/// key and tempo that a recording gets. The microphone isn't used.
struct TourRecordingPiece: View {
    let room: CGSize
    /// Record was pressed, which stops the tour's song.
    var recordPressed: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startedAt: Date?
    @State private var recorded = false

    var body: some View {
        let width = min(room.width - 56, 320)
        VStack(spacing: 22) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Group {
                    if let startedAt {
                        let seconds = Int(context.date.timeIntervalSince(startedAt))
                        Pill(text: "● \(seconds / 60):\(String(format: "%02d", seconds % 60))", tint: Theme.redTint, textColor: Theme.redText)
                    } else if recorded {
                        Pill(text: "A minor · 92 BPM", tint: Theme.honeyTint, textColor: Theme.honeyText)
                    } else {
                        Pill(text: "0:00")
                    }
                }
                .accessibilityIdentifier("tour-recording-pill")
            }
            levels(width: width)
                .frame(width: width, height: 56)
            button
        }
        .frame(width: room.width, height: room.height)
    }

    private var button: some View {
        let recording = startedAt != nil
        return Button {
            Haptics.tap()
            withAnimation(.spring(duration: 0.3, bounce: 0.2)) {
                if recording {
                    startedAt = nil
                    recorded = true
                } else {
                    startedAt = .now
                    recorded = false
                    recordPressed()
                }
            }
        } label: {
            ZStack {
                Circle().strokeBorder(Theme.ink.opacity(0.8), lineWidth: 4)
                RoundedRectangle(cornerRadius: recording ? 8 : 30, style: .continuous)
                    .fill(Color(Theme.oklch(0.62, 0.21, 26)))
                    .frame(width: recording ? 32 : 60, height: recording ? 32 : 60)
            }
            .frame(width: 78, height: 78)
            .contentShape(.circle)
        }
        .buttonStyle(SongsPressStyle())
        .accessibilityLabel(recording ? "Stop" : "Record")
        .accessibilityIdentifier("tour-record")
    }

    /// Bars that move while the made-up recording runs, and rest as dots otherwise.
    private func levels(width: CGFloat) -> some View {
        TimelineView(.animation(paused: startedAt == nil || reduceMotion)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 3) {
                ForEach(0 ..< 36, id: \.self) { i in
                    let wave = startedAt == nil ? 0 : 0.5 + 0.5 * sin(t * 5 + Double(i) * 0.7) * sin(t * 1.3 + Double(i) * 0.23)
                    Capsule()
                        .fill(startedAt == nil ? Theme.ink.opacity(0.25) : Color(Theme.oklch(0.75, 0.15, 26)))
                        .frame(height: max(5, 56 * wave))
                }
            }
            .frame(width: width, height: 56)
        }
        .accessibilityHidden(true)
    }
}
