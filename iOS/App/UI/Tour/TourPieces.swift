import SwiftUI

// The working pieces of the tour's cards. The key ring, the record, Tempo, Instruments and the lyrics are the player's
// own views on the demo's model; the gestures, the albums and the recording are small stand-ins that answer the same
// gestures as the screens that they show.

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

/// The ring of keys around the record, with the key that plays under it.
struct TourKeyPiece: View {
    let demo: TourDemo
    let room: CGSize

    var body: some View {
        let size = min(room.width - 48, room.height - 64, 380)
        VStack(spacing: 18) {
            Disc(ui: demo.ui, size: size)
            KeyChangeRow(ui: demo.ui, large: true)
                .frame(height: 40)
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
                .padding(.horizontal, 12)
                .padding(.vertical, 14)
                .frame(width: min(room.width - 32, 400))
                .tourGlass()
        }
        .frame(width: room.width, height: room.height)
    }
}

/// The record in the ring, where a slide down brings the lyrics onto the disc, and a pinch on them zooms into the full
/// screen lyrics over the whole card, as on the player.
struct TourLyricsPiece: View {
    let demo: TourDemo
    let room: CGSize

    var body: some View {
        let size = min(room.width - 48, room.height - 16, 380)
        let ui = demo.ui
        LyricsZoom(ui: ui, progress: ui.zoomHold ?? (ui.lyricsFull && demo.model.discFace == .lyrics ? 1 : 0), pinch: ui.pinch,
                   disc: Disc(ui: ui, size: size).frame(width: room.width, height: room.height),
                   full: FullLyrics(ui: ui))
            .frame(width: room.width, height: room.height)
    }
}

// MARK: Record

/// A record with the cover as its label, as the player draws it, without the player's gestures.
struct TourRecord: View {
    let image: UIImage?
    let size: CGFloat
    var spin = RecordSpin()
    var turning = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: !turning || reduceMotion)) { context in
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
            .rotationEffect(.degrees(spin.angle(at: turning ? context.date : .now)))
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

// MARK: Gestures

/// Songs of a made-up album, for the cards that show more than the demo song.
struct TourAlbum: Identifiable {
    let title: String
    let artist: String
    let songs: [String]
    var cover: UIImage?

    var id: String { title }

    func image(side: CGFloat) -> UIImage { cover ?? MockCovers.cover(for: title, side: side) }

    static let shelf: [TourAlbum] = [
        TourAlbum(title: "Low Tide", artist: "Ada Vale", songs: ["Paper Lanterns", "Salt and Cedar", "Northbound", "Glass Orchard"]),
        TourAlbum(title: "Field Notes", artist: "The Wending", songs: ["Copper Sky", "Small Hours", "Wireless"]),
        TourAlbum(title: "Quiet Engines", artist: "Mira Os", songs: ["Harbour Lights", "Night Ferry", "Signal Fires"]),
        TourAlbum(title: "Slow Rivers", artist: "June Harlow", songs: ["Morning Static", "Wide Water", "Lantern Road"]),
        TourAlbum(title: "Paper Moons", artist: "Ola Brandt", songs: ["Half Light", "Tin Roof", "Long Way Home"]),
        TourAlbum(title: "Night Drive", artist: "The Wending", songs: ["Exit Lights", "Sodium", "Overpass"]),
    ]
}

/// The record's slides: left for the next song, up for the track list, and down on the list's heading for the record
/// again. Each row ticks once its gesture was made.
struct TourGesturesPiece: View {
    let room: CGSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var at = 0
    @State private var drag: CGSize = .zero
    @State private var listShown = false
    @State private var listDrag: CGFloat = 0
    @State private var done: Set<Move> = []
    @State private var spin = RecordSpin(since: .now)

    enum Move: CaseIterable { case next, list, close }

    private let album = TourAlbum.shelf[0]

    var body: some View {
        let rows: CGFloat = 3 * 52 + 20
        let record = max(120, min(room.width * 0.6, room.height - rows - 70, 260))
        VStack(spacing: 14) {
            ZStack {
                if listShown {
                    trackList(width: min(room.width - 40, 360), height: record + 52)
                        .offset(y: max(0, listDrag))
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else {
                    VStack(spacing: 10) {
                        recordView(size: record)
                        VStack(spacing: 2) {
                            Text(album.songs[at])
                                .font(Theme.font(16, .bold))
                                .foregroundStyle(Theme.ink)
                            Text(album.artist)
                                .font(Theme.font(14, .medium))
                                .foregroundStyle(Theme.muted)
                        }
                        .lineLimit(1)
                    }
                    .transition(.opacity)
                }
            }
            .frame(height: record + 52)
            VStack(alignment: .leading, spacing: 4) {
                row(.next, gesture: "Slide the record left", result: "Next song")
                row(.list, gesture: "Slide the record up", result: "Show the track list")
                row(.close, gesture: "Slide down on the heading", result: "Show the record")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(width: min(room.width - 40, 360))
            .tourGlass(corner: 24)
        }
        .frame(width: room.width, height: room.height)
    }

    private func recordView(size: CGFloat) -> some View {
        let next = (at + 1) % album.songs.count
        return ZStack {
            TourRecord(image: album.image(side: 300), size: size, spin: spin)
                .offset(x: drag.width, y: min(0, drag.height))
            if !reduceMotion, let move = Move.allCases.first(where: { !done.contains($0) }), move != .close {
                TourFingerHint(move: move, size: size)
            }
        }
        .contentShape(.circle)
        .gesture(
            DragGesture(minimumDistance: 8)
                .onChanged { value in
                    let dx = value.translation.width, dy = value.translation.height
                    drag = abs(dx) > abs(dy) ? CGSize(width: dx, height: 0) : CGSize(width: 0, height: min(0, dy))
                }
                .onEnded { value in
                    let dx = value.translation.width, dy = value.translation.height
                    let px = value.predictedEndTranslation.width, py = value.predictedEndTranslation.height
                    if abs(dx) > abs(dy), dx < -60 || px < -160 {
                        skip(to: next, size: size, forward: true)
                    } else if abs(dx) > abs(dy), dx > 60 || px > 160 {
                        skip(to: (at - 1 + album.songs.count) % album.songs.count, size: size, forward: false)
                    } else if abs(dy) > abs(dx), dy < -50 || py < -140 {
                        Haptics.flip()
                        drag = .zero
                        withAnimation(.spring(duration: 0.35, bounce: 0)) { listShown = true }
                        tick(.list)
                    } else {
                        withAnimation(.spring(duration: 0.3, bounce: 0.2)) { drag = .zero }
                    }
                }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Record")
        .accessibilityAction(named: "Next song") { skip(to: next, size: size, forward: true) }
        .accessibilityAction(named: "Show the track list") {
            withAnimation { listShown = true }
            tick(.list)
        }
        .accessibilityIdentifier("tour-gesture-record")
    }

    /// The record flies off the way the finger slid it, and the next one comes in from the other side.
    private func skip(to target: Int, size: CGFloat, forward: Bool) {
        Haptics.tick()
        let away = (room.width + size) / 2 * (forward ? -1 : 1)
        withAnimation(.easeIn(duration: 0.18)) { drag = CGSize(width: away, height: 0) }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(180))
            at = target
            drag = CGSize(width: -away, height: 0)
            withAnimation(.spring(duration: 0.4, bounce: 0.1)) { drag = .zero }
        }
        if forward { tick(.next) }
    }

    private func tick(_ move: Move) {
        withAnimation(.snappy(duration: 0.25)) { _ = done.insert(move) }
    }

    private func trackList(width: CGFloat, height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 8) {
                Capsule().fill(Theme.ink.opacity(0.3)).frame(width: 36, height: 5)
                VStack(spacing: 2) {
                    Text(album.title).font(Theme.font(17, .bold)).foregroundStyle(Theme.ink)
                    Text(album.artist).font(Theme.font(13, .medium)).foregroundStyle(Theme.muted)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 8)
            .padding(.bottom, 12)
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 6)
                    .onChanged { listDrag = $0.translation.height }
                    .onEnded { value in
                        if value.translation.height > 40 || value.predictedEndTranslation.height > 120 {
                            Haptics.flip()
                            withAnimation(.spring(duration: 0.35, bounce: 0)) {
                                listShown = false
                                listDrag = 0
                            }
                            tick(.close)
                        } else {
                            withAnimation(.spring(duration: 0.3, bounce: 0.2)) { listDrag = 0 }
                        }
                    }
            )
            .accessibilityElement(children: .combine)
            .accessibilityAction(named: "Show the record") {
                withAnimation { listShown = false }
                tick(.close)
            }
            .accessibilityIdentifier("tour-track-heading")
            ForEach(Array(album.songs.enumerated()), id: \.offset) { i, title in
                HStack(spacing: 12) {
                    Text("\(i + 1)")
                        .font(Theme.font(13, .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.muted)
                        .frame(width: 14)
                    Text(title)
                        .font(Theme.font(15, i == at ? .bold : .medium))
                        .foregroundStyle(i == at ? Theme.honeyText : Theme.ink)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 18)
                .frame(height: 40)
            }
            Spacer(minLength: 0)
        }
        .frame(width: width, height: height)
        .tourGlass(corner: 26)
    }

    private func row(_ move: Move, gesture: String, result: String) -> some View {
        let ticked = done.contains(move)
        return HStack(spacing: 12) {
            ZStack {
                Circle()
                    .strokeBorder(Theme.ink.opacity(ticked ? 0 : 0.25), lineWidth: 1.5)
                if ticked {
                    Circle().fill(SongsPalette.honey)
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(SongsPalette.honeyInk)
                }
            }
            .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(gesture)
                    .font(Theme.font(15, .semibold))
                    .foregroundStyle(Theme.ink)
                Text(result)
                    .font(Theme.font(13, .medium))
                    .foregroundStyle(Theme.muted)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            Spacer(minLength: 0)
        }
        .frame(height: 48)
        .accessibilityElement(children: .combine)
        .accessibilityValue(ticked ? "Done" : "")
        .accessibilityIdentifier("tour-gesture.\(move)")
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

/// The vinyl cabinet's riffle: the sleeve in the middle lies flat and the others fold back above and below it. A slide
/// up or down riffles through them, a swipe sideways on the front cover turns it over to its songs, and a tap plays it.
struct TourAlbumsPiece: View {
    let demo: TourDemo
    let room: CGSize
    @State private var at: Double = 0
    @State private var start: Double?
    @State private var flipped = false
    @State private var played: String?

    private var albums: [TourAlbum] {
        var albums = TourAlbum.shelf
        // The demo song's album leads, with its own cover, when the song came with the app.
        if demo.live { albums.insert(TourAlbum(title: demo.song.album, artist: demo.song.artist, songs: [demo.song.title], cover: demo.cover), at: 0) }
        return albums
    }

    var body: some View {
        let albums = albums
        let side = max(120, min(room.width * 0.62, room.height * 0.5, 280))
        let front = min(albums.count - 1, max(0, Int(at.rounded())))
        VStack(spacing: 14) {
            ZStack {
                ForEach(Array(albums.enumerated()), id: \.element.id) { i, album in
                    sleeve(album, index: i, side: side, front: front)
                }
            }
            .frame(width: room.width, height: room.height - 60)
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { value in
                        guard abs(value.translation.height) > abs(value.translation.width) else { return }
                        if start == nil {
                            start = at
                            if flipped { withAnimation(.snappy) { flipped = false } }
                        }
                        at = min(Double(albums.count - 1), max(0, (start ?? at) - value.translation.height / 70))
                    }
                    .onEnded { value in
                        defer { start = nil }
                        let dx = value.translation.width, dy = value.translation.height
                        if start == nil, abs(dx) > abs(dy), abs(dx) > 40 || abs(value.predictedEndTranslation.width) > 120 {
                            Haptics.flip()
                            withAnimation(.spring(duration: 0.45, bounce: 0)) { flipped.toggle() }
                            return
                        }
                        let target = ((start ?? at) - value.predictedEndTranslation.height / 70).rounded()
                        let landed = min(Double(albums.count - 1), max(0, target))
                        if Int(landed) != front { Haptics.tick() }
                        withAnimation(.spring(duration: 0.4, bounce: 0)) { at = landed }
                    }
            )
            VStack(spacing: 2) {
                Text(albums[front].title)
                    .font(Theme.font(16, .bold))
                    .foregroundStyle(Theme.ink)
                Text(albums[front].artist)
                    .font(Theme.font(14, .medium))
                    .foregroundStyle(Theme.muted)
            }
            .lineLimit(1)
            .frame(height: 46)
        }
        .frame(width: room.width, height: room.height)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tour-albums")
    }

    private func sleeve(_ album: TourAlbum, index: Int, side: CGFloat, front: Int) -> some View {
        let d = Double(index) - at
        let near = min(1, abs(d))
        let sign: Double = d < 0 ? -1 : 1
        let y = abs(d) <= 1 ? d * (side * 0.5 + 12) : sign * (side * 0.5 + 12 + (abs(d) - 1) * 20)
        let isFront = index == front
        let turned = isFront && flipped
        return ZStack {
            Image(uiImage: album.image(side: 400))
                .resizable()
                .scaledToFill()
                .frame(width: side, height: side)
                .clipShape(.rect(cornerRadius: 5, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(.white.opacity(0.22), lineWidth: 0.75))
                .overlay {
                    if played == album.id, isFront {
                        Image(systemName: "play.fill")
                            .font(.system(size: side * 0.16, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(side * 0.08)
                            .background(.black.opacity(0.35), in: .circle)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .opacity(turned ? 0 : 1)
            back(album, side: side)
                .opacity(turned ? 1 : 0)
                .rotation3DEffect(.degrees(180), axis: (x: 0, y: 1, z: 0))
        }
        .rotation3DEffect(.degrees(turned ? 180 : 0), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
        .shadow(color: Theme.shadow, radius: 12, y: 8)
        .brightness(-0.28 * near)
        .rotation3DEffect(.degrees(-sign * 68 * near), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
        .offset(y: y)
        .zIndex(-abs(d))
        .opacity(abs(d) > 5 ? 0 : 1)
        .onTapGesture {
            guard isFront else {
                withAnimation(.spring(duration: 0.4, bounce: 0)) { at = Double(index) }
                return
            }
            Haptics.tap()
            withAnimation(.snappy) { played = album.id }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.2))
                withAnimation(.easeOut) { if played == album.id { played = nil } }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(album.title)
        .accessibilityHidden(abs(d) > 0.5)
        .accessibilityAction(named: "Songs") { withAnimation { flipped.toggle() } }
    }

    /// The back of the sleeve: the album's songs.
    private func back(_ album: TourAlbum, side: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: side * 0.035) {
            Text(album.title)
                .font(Theme.font(max(13, side * 0.07), .bold))
                .foregroundStyle(Theme.ink)
            ForEach(Array(album.songs.enumerated()), id: \.offset) { i, title in
                HStack(spacing: 8) {
                    Text("\(i + 1)").monospacedDigit().foregroundStyle(Theme.muted)
                    Text(title).foregroundStyle(Theme.ink)
                }
                .font(Theme.font(max(12, side * 0.055), .medium))
                .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(side * 0.08)
        .frame(width: side, height: side, alignment: .topLeading)
        .background(Theme.card, in: .rect(cornerRadius: 5, style: .continuous))
        .accessibilityIdentifier("tour-sleeve-back")
    }
}

// MARK: Recording

/// The record button: a tap starts a made-up recording with its time and levels, and a second tap stops it, with the
/// key and tempo that a recording gets. The microphone isn't used.
struct TourRecordingPiece: View {
    let room: CGSize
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
