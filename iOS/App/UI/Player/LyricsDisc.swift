import SwiftUI

/// The lyrics in the place of the disc, with the ring hidden, floating over the cover's glow without a background, the
/// way Apple Music shows them: the current line in honey, the others dimmer and blurred the further they are from it,
/// and fading out at the top and the bottom. A tap on a line plays the song from a second before that line, a tap
/// anywhere else plays or pauses, and a pinch out (on the disc, which holds the pinch) zooms into the full screen
/// lyrics on the line in the middle. The lyrics come down onto the disc from above after a slide down on the record,
/// and a swipe left or right sends them back up and away and brings the record back (`HigherPlane` in Disc.swift).
struct LyricsDisc: View {
    @Environment(AppModel.self) private var model
    @Environment(\.turnPage) private var turnPage
    @Environment(\.lyricsPinch) private var pinch
    let ui: PlayerUI
    /// The disc's square, or the room of tall lyrics.
    let room: CGSize
    /// Tall lyrics lay their lines out as the full screen lyrics do, with the credit after the last line.
    var tall = false

    var body: some View {
        let zoom = LyricsLayout.zoomPoint(in: CGRect(origin: .zero, size: room), full: tall)
        LyricsContent(ui: ui, width: room.width, height: room.height, full: tall, ends: tall)
            .frame(width: room.width, height: room.height)
            .contentShape(Rectangle())
            .onTapGesture { playPause(model.player) }
            // A pinch out grows the lyrics a little while the fingers move, around the line that the zoom to the full
            // screen keeps in place. The disc that catches the pinch keeps its size.
            .scaleEffect(pinch, anchor: UnitPoint(x: zoom.x / max(1, room.width), y: zoom.y / max(1, room.height)))
            // Read outside the pinch's scale, which only draws the lyrics larger.
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(LyricsLayout.zoomSpace)) } action: {
                ui.discLyricsFrame = $0
                ui.discZoomPoint = tall ? LyricsLayout.zoomPoint(in: $0, full: true) : nil
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 10, coordinateSpace: .global)
                    .onChanged { _ in ui.lyricsDraggedAt = .now }
                    .onEnded { value in
                        ui.lyricsDraggedAt = .now
                        // A swipe from a side of the screen turns the page back to the albums instead.
                        guard !ui.pinching, !EdgeSwipe.inBand(value.startLocation.x) else { return }
                        let dx = value.translation.width, dy = value.translation.height
                        // Without lines to scroll, a swipe up or down turns the page to the songs.
                        if abs(dy) > abs(dx) * 1.3, !hasLines, abs(dy) > 50 || abs(value.predictedEndTranslation.height) > 120 {
                            turnPage(dy < 0 ? .up : .down)
                            return
                        }
                        guard abs(dx) > abs(dy) * 1.3, abs(dx) > 50 || abs(value.predictedEndTranslation.width) > 120 else { return }
                        ui.showDiscFace(.record, of: model)
                    }
            )
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lyrics")
            .accessibilityAction(named: "Fill screen") { ui.setLyricsFull(true) }
            .accessibilityAction(named: "Record") { ui.showDiscFace(.record, of: model) }
    }

    private var hasLines: Bool {
        if case .ready = model.lyrics { return true }
        return false
    }
}

/// A tap on the lyrics away from their lines plays or pauses, as a tap on the record does.
@MainActor func playPause(_ player: Player) {
    guard player.song != nil else { return }
    player.togglePlay()
    Haptics.tap()
}

/// What the lyrics show, on the disc or over the full screen: the lines with the source's credit at the bottom,
/// "Lyrics unavailable" with Retry, a spinner while they load, and the progress of lyrics that no source has while
/// they are written by ear, which turns red with Retry when that fails.
struct LyricsContent: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI
    let width: CGFloat
    let height: CGFloat
    var full = false
    /// The credit follows the last line and scrolls with the lines.
    var ends = false
    /// In a panel with its own timing over the lyrics (`PanelLyricsTiming`), so the top row leaves it out.
    var panel = false

    var body: some View {
        ZStack {
            switch model.lyrics {
            case let .ready(lines, credit, estimated):
                // Over the full screen, the lines get all the height, without the row of the chords and the credit.
                // Lyrics that a zoom brings in open on the line that the other face showed. Lines with estimated times
                // get no chords, which would land on the wrong words.
                let chords = estimated ? [] : model.lyricsChords.fitted(for: model.player.song)
                LyricsLines(ui: ui, lines: lines, width: width, height: height, full: full, credited: (credit != nil || !chords.isEmpty) && !full,
                            credit: ends ? credit : nil,
                            start: ui.zoomLine ?? model.currentLyric.index,
                            chords: model.lyricsChords.shown ? chords : [], chordMove: model.player.semitones - model.lyricsChords.capo)
                    .task(id: estimated ? nil : model.player.song?.id) {
                        guard !estimated else { return }
                        let song = model.player.song
                        model.lyricsChords.follow(song, file: song.flatMap { model.player.demoFiles[$0.id] ?? model.player.demoFile ?? model.fileOnPhone(of: $0) },
                                                  duration: model.player.duration > 0 ? model.player.duration : song?.duration ?? 0)
                        model.lyricsChords.refreshCapo()
                    }
                if !full {
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        LyricsFoot(ui: ui, credit: credit, chords: chords.isEmpty ? nil : model.lyricsChords, width: width, height: height)
                    }
                }
            case .unavailable, .none:
                if model.player.song?.session != nil {
                    // A track of a session album has no lyrics: its waveform shows in lines instead.
                    SessionTrackLines(width: width, height: height)
                } else {
                    VStack(spacing: 8) {
                        StatePill(text: "Lyrics unavailable")
                        if model.player.song != nil {
                            RetryButton { model.retryLyrics() }
                                .accessibilityIdentifier("lyricsRetry")
                        }
                    }
                }
            case let .writing(progress):
                StatePill(text: progress.map { "Transcribing lyrics \(Int(($0 * 100).rounded(.down)))%" } ?? "Transcribing lyrics")
                    .contentTransition(.numericText())
                    .animation(.snappy(duration: 0.2), value: progress)
                    .accessibilityIdentifier("lyricsWriting")
            case .writeFailed:
                HStack(spacing: 8) {
                    // The pill's identifier goes on before the ✕, which keeps its own.
                    StatePill(text: "Transcribe failed", tint: Theme.redTint, color: Theme.redText)
                        .accessibilityIdentifier("lyricsWriteFailed")
                        .overlay(alignment: .topTrailing) {
                            Button {
                                model.lyrics = .unavailable
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8, weight: .heavy))
                                    .foregroundStyle(Theme.ink)
                                    .frame(width: 18, height: 18)
                                    .background(Theme.card, in: .circle)
                                    .overlay(Circle().strokeBorder(Theme.cardLine, lineWidth: 1))
                                    .padding(10)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .offset(x: 18, y: -18)
                            .accessibilityLabel("Dismiss")
                            .accessibilityIdentifier("lyricsWriteDismiss")
                        }
                    RetryButton { model.retryWritingLyrics() }
                        .accessibilityIdentifier("lyricsWriteRetry")
                }
            case .loading:
                ProgressView()
                    .tint(Theme.muted)
            }
        }
        .frame(width: width, height: height)
        .onAppear { if !panel { ui.lyricsViews += 1 } }
        .onDisappear { if !panel { ui.lyricsViews -= 1 } }
    }
}

/// "Lyrics unavailable", "Transcribing lyrics 40%" and "Transcribe failed": one capsule in the middle of the lyrics.
private struct StatePill: View {
    let text: String
    var tint: Color = Theme.fill
    var color: Color = Theme.muted

    var body: some View {
        Text(text)
            .font(Theme.font(13, .semibold))
            .monospacedDigit()
            .foregroundStyle(color)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(tint, in: .capsule)
    }
}

private struct RetryButton: View {
    let action: () -> Void

    var body: some View {
        Button("Retry", action: action)
            .buttonStyle(.plain)
            .font(Theme.font(14, .bold))
            .foregroundStyle(Color(Theme.honeyInk))
            .padding(.horizontal, 16)
            .frame(height: 34)
            .background(Color(Theme.honey), in: .capsule)
    }
}

/// The lines, scrolled so that the current one sits in the upper third: inside the disc's circle, or larger over the
/// full screen. A tap on a line plays the song from a second before the line starts, so the music leads into it.
///
/// A finger that scrolls the lines takes them over: they stay where the finger left them while the song plays on, and
/// the line at the height of the current one is the sharp one, with the others dimmer and blurred around it. After 10
/// seconds without a touch, or a tap on a line, they scroll back to the current line and follow it again.
private struct LyricsLines: View {
    @Environment(AppModel.self) private var model
    /// Beside the record in a wide window, the lines start along a circle around the ring.
    @Environment(\.lyricsCurve) private var curve
    @Environment(\.lyricsFont) private var font
    let ui: PlayerUI
    let lines: [LyricLine]
    let width: CGFloat
    let height: CGFloat
    var full = false
    /// The credit pill sits at the bottom, so the lines fade out above it instead of running under it.
    var credited = false
    /// The source of the lyrics, after the last line.
    var credit: String?
    /// The chords of the song, which sit over the lines that they are played under, moved by `chordMove` semitones.
    var chords: [ChordMark] = []
    var chordMove = 0
    /// The line tapped a moment ago, which keeps its highlight a little longer than a quick tap would.
    @State private var tapped: Int?
    @State private var tapFade: Task<Void, Never>?
    @State private var position = ScrollPosition(idType: Int.self)
    /// The lines scroll with the song. A finger that scrolls them turns this off until `Self.browseTime` passes
    /// without a touch.
    @State private var following = true
    /// The line at the height of the current line while a finger has the lines, which is drawn sharp.
    @State private var browsed: Int?
    @State private var resume: Task<Void, Never>?
    /// The line that a finger holds until it is sung, which sets the timing of the lyrics as the finger lifts.
    @State private var held: Int?
    /// When a hold last began or ended: the lift of its finger isn't a tap on the line.
    @State private var heldAt = Date.distantPast
    /// The line that the lyrics open on.
    private let start: Int

    init(ui: PlayerUI, lines: [LyricLine], width: CGFloat, height: CGFloat, full: Bool, credited: Bool, credit: String? = nil, start: Int?, chords: [ChordMark] = [],
         chordMove: Int = 0) {
        self.ui = ui
        self.lines = lines
        self.width = width
        self.height = height
        self.full = full
        self.credited = credited
        self.credit = credit
        self.chords = chords
        self.chordMove = chordMove
        self.start = min(max(0, start ?? 0), max(0, lines.count - 1))
    }

    private var lift: CGFloat { LyricsLook.lift }

    /// The chords that change during the line, as the Mac places them over its lyrics.
    private func marks(of index: Int) -> [ChordMark] {
        guard !chords.isEmpty else { return [] }
        let start = lines[index].time, end = next(after: index)
        return chords.filter { $0.time >= start - 0.3 && $0.time < end - 0.3 }
    }

    /// The timing that puts the line at `index` where the song is now.
    private func timing(for index: Int) -> Double {
        let shift = model.lyricsTiming?.shift ?? 0
        return LyricsShift.clamped(shift + model.player.engine.currentTime - lines[index].time)
    }

    /// A finger that stays on a line while the song plays holds it, and lets it go as the line is sung, which moves all
    /// the lines so that this one starts there. A finger that slides away first changes nothing.
    private func hold(_ index: Int, anchor: UnitPoint) -> LineHold {
        LineHold { phase in
            switch phase {
            case .began:
                guard model.player.isPlaying, model.lyricsMark != nil, lines.indices.contains(index) else { return }
                held = index
                heldAt = .now
                following = false
                browsed = index
                resume?.cancel()
                Haptics.flip()
            case let .moved(distance):
                if held == index, distance > Self.holdSlip { release(anchor: anchor) }
            case .lifted:
                guard held == index else { return }
                let shift = timing(for: index)
                release(anchor: anchor, line: index)
                Haptics.flip()
                // Not inside the recognizer's callback: SwiftUI redraws there as soon as a value is about to change, so
                // the Timing control was drawn with the old one.
                Task { @MainActor in
                    model.setLyricsShift(shift)
                    ui.linesTimed += 1
                }
            case .cancelled:
                if held == index { release(anchor: anchor) }
            }
        }
    }

    /// How far a finger that holds a line slides before it lets the line go without a change.
    private static var holdSlip: CGFloat { 48 }

    private func release(anchor: UnitPoint, line: Int? = nil) {
        held = nil
        heldAt = .now
        following = true
        browsed = nil
        withAnimation(.spring(duration: 0.55, bounce: 0.1)) {
            position.scrollTo(id: line ?? model.currentLyric.index ?? 0, anchor: anchor)
        }
    }

    private func next(after index: Int) -> Double {
        lines.indices.contains(index + 1) ? lines[index + 1].time : .infinity
    }

    /// How long the lines stay where a finger left them before they scroll back to the current line.
    private static var browseTime: Duration { .seconds(10) }

    var body: some View {
        let current = model.currentLyric.index
        let curve = full ? nil : curve
        let margin = curve != nil ? 0 : LyricsLayout.margin(width: width, full: full)
        let lineWidth = (curve?.lineWidth(in: width) ?? width - 2 * margin) / lift
        // Beside the ring, the current line is level with its middle.
        let anchor = curve.map { UnitPoint(x: 0.5, y: $0.centre.y / max(1, height)) } ?? LyricsLayout.anchor(full: full)
        // The rows touch, with the room between the lines inside them, so a tap between two lines still lands on one.
        let gap: CGFloat = 2 + (full ? 7 : 6) / 2
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(lines.indices, id: \.self) { i in
                    let isCurrent = i == current
                    // The sharp line is the current one, or the one at its height while a finger has the lines.
                    let focus = following ? current : browsed ?? current
                    let distance = focus.map { i - $0 } ?? 1
                    let size = font ?? LyricsLayout.fontSize(full: full)
                    Button {
                        play(from: i)
                    } label: {
                        Text(lines[i].text)
                            .font(Theme.font(size, .heavy))
                            .foregroundStyle(isCurrent ? Theme.honeyText : Theme.ink.opacity(LyricsLook.opacity(distance)))
                            .multilineTextAlignment(.leading)
                            .modifier(LineChords(marks: marks(of: i), line: lines[i].time, next: next(after: i), move: chordMove, size: size,
                                                 opacity: isCurrent ? 1 : LyricsLook.opacity(distance)))
                            .frame(width: lineWidth, alignment: .leading)
                            .scaleEffect(isCurrent ? lift : 1, anchor: .leading)
                            .blur(radius: LyricsLook.blur(distance))
                            .lyricsZoomBlur()
                            .padding(.vertical, gap)
                            .padding(.leading, margin)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(LyricLineStyle(inset: max(0, margin - 10), lit: tapped == i || held == i))
                    .overlay(alignment: .topTrailing) {
                        if held == i {
                            HeldTiming { timing(for: i) }
                                .padding(.trailing, max(10, margin))
                                // Clear of the finger on the line.
                                .offset(y: -30)
                                .transition(.opacity)
                        }
                    }
                    .opacity(held == nil || held == i ? 1 : 0.35)
                    .animation(.smooth(duration: 0.2), value: held)
                    .gesture(hold(i, anchor: anchor))
                    .zIndex(held == i ? 1 : 0)
                    // The whole row moves with its line, the fill of a tap too, so the room that the line leaves free
                    // beside the ring plays or pauses as the rest of the band does.
                    .modifier(CurveIndent(curve: curve))
                    .onGeometryChange(for: Bool.self) { proxy in
                        let frame = proxy.frame(in: .scrollView)
                        let y = height * anchor.y
                        return frame.minY <= y && frame.maxY > y
                    } action: { atAnchor in
                        guard atAnchor else { return }
                        ui.lyricsLine = i
                        if !following { browsed = i }
                    }
                    .id(i)
                    .accessibilityAddTraits(isCurrent ? .isSelected : [])
                    .accessibilityIdentifier("lyric-\(i)")
                }
                if let credit {
                    CreditPill(ui: ui, credit: credit, ending: true)
                        .padding(.leading, margin)
                        .padding(.top, 14)
                }
            }
            .scrollTargetLayout()
            // Room above the first line and below the last one, so that every line can reach the height where the
            // current line sits, the last one too. The zoom to and from the full screen expects the line there.
            .padding(.top, height * 0.45)
            .padding(.bottom, height * max(0.45, 1 - anchor.y))
            .animation(.spring(duration: 0.45, bounce: 0.12), value: current)
        }
        .scrollPosition($position, anchor: anchor)
        .scrollIndicators(.hidden)
        .scrollDisabled(held != nil)
        .onScrollPhaseChange { _, phase in
            switch phase {
            case .interacting, .decelerating:
                // A finger scrolls the lines, or they glide on after it: they stay where it leaves them.
                if following {
                    following = false
                    browsed = ui.lyricsLine
                }
                resume?.cancel()
            case .idle:
                guard !following, held == nil else { return }
                resume?.cancel()
                resume = Task { @MainActor in
                    try? await Task.sleep(for: Self.browseTime)
                    guard !Task.isCancelled else { return }
                    follow(anchor: anchor)
                }
            default:
                break
            }
        }
        .onDisappear { resume?.cancel() }
        .onAppear {
            // The lyrics open already on their line, without scrolling there from the first line, which made people
            // feel sick. A scroll position given before the lines are laid out is ignored, so it is set here, before
            // the first frame that shows them.
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { position.scrollTo(id: start, anchor: anchor) }
        }
        .onChange(of: current) {
            guard following else { return }
            withAnimation(.spring(duration: 0.55, bounce: 0.1)) {
                position.scrollTo(id: current ?? 0, anchor: anchor)
            }
        }
        .onChange(of: chords) {
            // The chords come in after the lines are laid out, or are shown and hidden, and change the height of every
            // row above the current line, which left the scroll position far from it, on empty space, until the next
            // line.
            guard following else { return }
            Task { @MainActor in
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { position.scrollTo(id: model.currentLyric.index ?? 0, anchor: anchor) }
            }
        }
        .mask {
            // The lines fade out towards the top and the bottom, with no edge to the area that holds them.
            LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: full ? 0.1 : 0.2),
                .init(color: .black, location: credited ? 0.74 : full ? 0.86 : 0.82),
                .init(color: .clear, location: credited ? 0.88 : 1),
            ], startPoint: .top, endPoint: .bottom)
        }
    }

    /// Plays the song from a second before the line starts (never before the start of the song), so the music leads
    /// into the line, and lights the line for a moment. A finger that swiped and lifted over a line plays nothing.
    private func play(from i: Int) {
        guard !ui.lyricsJustDragged, held == nil, Date.now.timeIntervalSince(heldAt) > 0.4 else { return }
        resume?.cancel()
        following = true
        browsed = nil
        model.player.seek(to: max(0, lines[i].time - 1))
        Haptics.tick()
        tapped = i
        tapFade?.cancel()
        tapFade = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            tapped = nil
        }
    }

    /// The lines scroll back to the current one and follow the song again.
    private func follow(anchor: UnitPoint) {
        following = true
        browsed = nil
        withAnimation(.spring(duration: 0.55, bounce: 0.1)) {
            position.scrollTo(id: model.currentLyric.index ?? 0, anchor: anchor)
        }
    }
}

/// A finger that stays on a line. The system's recognizer gives way to a scroll that starts first, which a long press
/// followed by a drag in SwiftUI doesn't.
private struct LineHold: UIGestureRecognizerRepresentable {
    enum Phase { case began, moved(CGFloat), lifted, cancelled }
    let changed: (Phase) -> Void

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var start = CGPoint.zero

        /// The line's button has the touch from the start and would keep the hold from beginning. A scroll still ends it.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            !(other is UIPanGestureRecognizer)
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let press = UILongPressGestureRecognizer()
        press.minimumPressDuration = 0.4
        press.delegate = context.coordinator
        return press
    }

    func handleUIGestureRecognizerAction(_ press: UILongPressGestureRecognizer, context: Context) {
        let point = press.location(in: nil)
        switch press.state {
        case .began:
            context.coordinator.start = point
            changed(.began)
        case .changed:
            changed(.moved(hypot(point.x - context.coordinator.start.x, point.y - context.coordinator.start.y)))
        case .ended: changed(.lifted)
        case .cancelled, .failed: changed(.cancelled)
        default: break
        }
    }
}

/// The timing that a lift would set now, over the line that a finger holds.
private struct HeldTiming: View {
    let timing: () -> Double

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.05)) { _ in
            HStack(spacing: 6) {
                Text("Timing").foregroundStyle(Theme.muted)
                Text(LyricsShift.label(timing())).monospacedDigit().foregroundStyle(Theme.ink)
            }
            .font(Theme.font(13, .bold))
            .fixedSize()
            .padding(.horizontal, 11)
            .frame(height: 28)
            .background(.regularMaterial, in: .capsule)
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("lyricsHeldTiming")
    }
}

/// A line of the lyrics lights up with a soft fill behind it while it is pressed or was just tapped, and the fill fades
/// out once the finger lifts.
private struct LyricLineStyle: ButtonStyle {
    /// How far the fill stays from each side of the row, which spans the whole width of the lyrics.
    let inset: CGFloat
    let lit: Bool

    func makeBody(configuration: Configuration) -> some View {
        let on = configuration.isPressed || lit
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Theme.fill)
                    .padding(.horizontal, inset)
                    .opacity(on ? 1 : 0)
                    .animation(on ? .easeOut(duration: 0.08) : .easeOut(duration: 0.5), value: on)
            }
    }
}

/// The bottom of the lyrics on the disc, from a little above the credit to the edge, where the lines have faded out. A
/// swipe up or down that starts there sends the lyrics away and brings the record back, as a swipe sideways does,
/// since the lines above it scroll with a swipe up or down.
private struct LyricsFoot: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI
    let credit: String?
    /// The song's chords were found: the Chords pill and the capo sit before the credit, with a line between them.
    let chords: LyricsChords?
    let width: CGFloat
    let height: CGFloat
    @Environment(\.lyricsCurve) private var curve

    var body: some View {
        let bottom = curve != nil ? 4 : width * 0.07
        HStack(spacing: 8) {
            if let chords { LyricsChordsGroup(chords: chords, ui: ui) }
            if chords != nil, credit != nil { LyricsRowSeparator() }
            if let credit {
                CreditPill(ui: ui, credit: credit)
            }
        }
        // Beside the ring, the credit starts on the curve, under the lines.
        .frame(maxWidth: .infinity, alignment: curve != nil ? .leading : .center)
        .padding(.leading, curve.map { $0.indent(height - bottom - 18) } ?? 0)
        .frame(height: 22 + 14, alignment: .bottom)
        .padding(.bottom, bottom)
        .contentShape(Rectangle())
        .simultaneousGesture(
            DragGesture(minimumDistance: 10)
                .onChanged { _ in ui.lyricsDraggedAt = .now }
                .onEnded { value in
                    ui.lyricsDraggedAt = .now
                    guard !ui.pinching else { return }
                    let dx = value.translation.width, dy = value.translation.height
                    let predicted = value.predictedEndTranslation.height
                    guard abs(dy) > abs(dx) * 1.3, abs(dy) > 40 || abs(predicted) > 100 else { return }
                    ui.showDiscFace(.record, of: model)
                }
        )
    }
}

/// The source of the lyrics, which opens its site.
private struct CreditPill: View {
    let ui: PlayerUI
    let credit: String
    /// After the last line, as a quiet line of its own instead of a pill.
    var ending = false
    @Environment(\.openURL) private var openURL

    private var url: URL? {
        #if APPSTORE
            nil
        #else
            switch credit.lowercased() {
            case "lrclib": URL(string: "https://lrclib.net")
            case "lrc.red": URL(string: "https://lrc.red")
            case "netease": URL(string: "https://music.163.com")
            case "amll": URL(string: "https://github.com/Steve-xmh/amll-ttml-db")
            default: nil
            }
        #endif
    }

    var body: some View {
        Button {
            guard let url, !ui.lyricsJustDragged else { return }
            openURL(url)
        } label: {
            let source = url == nil ? credit : "\(credit) ↗"
            if ending {
                // Lyrics written by ear already say how: "Transcribed by Whisper".
                Text(credit.hasPrefix("Transcribed") ? source : "Lyrics from \(source)")
                    .font(Theme.font(14, .semibold))
                    .foregroundStyle(Theme.muted)
                    .frame(height: 44)
                    .contentShape(Rectangle())
            } else {
                Text(source)
                    .font(Theme.font(12, .bold))
                    .foregroundStyle(Theme.muted)
                    .padding(.horizontal, 9)
                    .frame(height: 22)
                    .background(.ultraThinMaterial, in: .capsule)
            }
        }
        .buttonStyle(.plain)
        .disabled(url == nil)
        .accessibilityIdentifier("lyricsCredit")
    }
}

/// The chords over a line, each as far along the line as it comes in time, in honey, as on the Mac.
private struct LineChords: ViewModifier {
    let marks: [ChordMark]
    let line: Double
    let next: Double
    let move: Int
    let size: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
        if marks.isEmpty {
            content
        } else {
            let height = (size * 0.8).rounded()
            let length = max(0.5, (next.isFinite ? next : line + 4) - line)
            content
                .padding(.top, height)
                .overlay(alignment: .topLeading) {
                    ChordRow(fractions: marks.map { CGFloat(min(1, max(0, ($0.time - line) / length))) }) {
                        ForEach(Array(marks.enumerated()), id: \.offset) { _, mark in
                            Text(mark.name(moved: move))
                                .font(Theme.font((size * 0.66).rounded(), .heavy))
                                .foregroundStyle(Theme.honeyText.opacity(opacity))
                                .fixedSize()
                        }
                    }
                    .frame(height: height, alignment: .top)
                    .accessibilityHidden(true)
                }
        }
    }
}

/// Moves a line of the lyrics to where the curve beside the ring starts it, at the height where the line is now. The
/// lines scroll, so each frame reads the height again.
private struct CurveIndent: ViewModifier {
    let curve: LyricsCurve?

    func body(content: Content) -> some View {
        if let curve {
            content.visualEffect { content, proxy in
                content.offset(x: curve.indent(proxy.frame(in: .named(LyricsCurve.space)).midY))
            }
        } else {
            content
        }
    }
}
