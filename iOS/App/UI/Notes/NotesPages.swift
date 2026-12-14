import SwiftUI

/// Tab or sheet music on pages, laid out and drawn by the Mac's notes window (`NotesLayout`, `NotesPainter`). A page is
/// split into a top half and a bottom half: once the song reaches the bottom half, the top half shows the next page, so
/// the eyes never wait for a turn. The line moves through the bars at the song's time and the notes light like phosphor
/// as it passes. A tap plays from the place under it, or from a note within reach of it; holding, then sliding sets a
/// region loop that covers every note it cuts; a swipe turns the page.
struct NotesPages: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    let book: NotesBook
    let view: NotesView
    let scale: CGFloat
    let pager: NotesPager
    @State private var cache = NotesLayoutCache()
    @State private var touch = NotesTouch()
    /// The loop that a slide is setting, from where it started to the finger, in beats.
    @State private var dragged: (from: Double, to: Double)?
    /// A page that the pager asked for, which shows while the player catches up with the seek.
    @State private var asked: (page: Int, at: Date)?

    var body: some View {
        GeometryReader { space in
            let (layout, scale) = cache.layout(score: book.score, version: book.version, view: view, size: space.size, scale: self.scale)
            let painter = painter(layout)
            let shown = shown(layout)
            ZStack(alignment: .topLeading) {
                NotesHalf(painter: painter, layout: layout, page: shown.top, top: true, scale: scale, version: book.version, dark: scheme == .dark)
                    .equatable()
                    .id("top-\(shown.top)")
                    .transition(.opacity)
                NotesHalf(painter: painter, layout: layout, page: shown.bottom, top: false, scale: scale, version: book.version, dark: scheme == .dark)
                    .equatable()
                    .id("bottom-\(shown.bottom)")
                    .transition(.opacity)
                region(painter, shown: shown, scale: scale)
                NotesPlayheadCanvas(painter: painter, shown: shown, scale: scale)
            }
            .animation(.easeInOut(duration: 0.28), value: shown.top)
            .animation(.easeInOut(duration: 0.28), value: shown.bottom)
            .frame(width: space.size.width, height: space.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .notesPageElement(view == .tab ? .tab : .sheet, pager: pager)
            .gesture(gesture(layout, shown: shown, scale: scale))
            .onChange(of: shown.bottom, initial: true) { pager.page = shown.bottom }
            .onChange(of: layout.pages, initial: true) {
                pager.count = layout.pages
                pager.go = { page in go(to: page, layout: layout) }
            }
        }
        .clipped()
    }

    private func painter(_ layout: NotesLayout) -> NotesPainter {
        var painter = NotesPainter(score: book.score, layout: layout, byBar: book.byBar, ink: NotesColors.ink(scheme), paper: NotesColors.paper(scheme),
                                   accent: NotesAccent.color(scheme), until: book.transcribed?.upperBound ?? .infinity)
        painter.from = book.transcribed?.lowerBound ?? 0
        return painter
    }

    /// The pages of the two halves at the song's time, or the page that the pager asked for while the seek lands.
    private func shown(_ layout: NotesLayout) -> (top: Int, bottom: Int) {
        let pages = layout.pagesShown(at: model.player.time, in: book.score)
        if let asked, Date().timeIntervalSince(asked.at) < 1.5, pages.bottom != asked.page {
            return (asked.page, asked.page)
        }
        return pages
    }

    private func go(to page: Int, layout: NotesLayout) {
        guard page >= 0, page < layout.pages else { return }
        let barsPerPage = layout.linesPerPage * layout.barsPerLine
        asked = (page, Date())
        // A hundredth of a second into the page, so the rounding of the seek never lands on the page before.
        model.player.seek(to: book.score.time(at: Double(page * barsPerPage * Score.beatsPerBar)) + 0.01)
    }

    // MARK: Region loop

    @ViewBuilder private func region(_ painter: NotesPainter, shown: (top: Int, bottom: Int), scale: CGFloat) -> some View {
        let beats = book.score.beats
        let span: (Double, Double)? = dragged.map { (min($0.from, $0.to), max($0.from, $0.to)) }
            ?? model.player.loop.map { (Score.position(of: $0.lowerBound, in: beats), Score.position(of: $0.upperBound, in: beats)) }
        if let (start, end) = span {
            let accent = NotesAccent.color(scheme)
            let rects = painter.region(from: start, to: end, page: shown.top, rows: painter.layout.rows(top: true))
                + painter.region(from: start, to: end, page: shown.bottom, rows: painter.layout.rows(top: false))
            ZStack(alignment: .topLeading) {
                ForEach(Array(rects.enumerated()), id: \.offset) { _, rect in
                    RoundedRectangle(cornerRadius: 5 * scale)
                        .fill(accent.opacity(0.16))
                        .overlay(RoundedRectangle(cornerRadius: 5 * scale).strokeBorder(accent.opacity(0.55), lineWidth: 1))
                        .frame(width: rect.width * scale, height: rect.height * scale)
                        .offset(x: rect.minX * scale, y: rect.minY * scale)
                }
            }
            .allowsHitTesting(false)
            .animation(dragged == nil ? .easeOut(duration: 0.18) : nil, value: [start, end])
            .accessibilityHidden(true)
        }
    }

    // MARK: Touches

    private func gesture(_ layout: NotesLayout, shown: (top: Int, bottom: Int), scale: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let point = CGPoint(x: value.location.x / scale, y: value.location.y / scale)
                switch touch.moved(value) {
                case .loop:
                    let start = CGPoint(x: value.startLocation.x / scale, y: value.startLocation.y / scale)
                    dragged = (position(start, layout, shown), position(point, layout, shown))
                case .waiting, .swipe, .tap:
                    break
                }
            }
            .onEnded { value in
                defer {
                    dragged = nil
                    touch = NotesTouch()
                }
                switch touch.ended(value) {
                case .loop:
                    guard let dragged, abs(dragged.to - dragged.from) >= 0.25 else { return }
                    // The loop covers every note that it would cut, as on the Mac.
                    let beats = book.score.encompassing(from: min(dragged.from, dragged.to), to: max(dragged.from, dragged.to))
                    model.player.setLoop(book.score.time(at: beats.start) ... book.score.time(at: beats.end))
                    Haptics.tap()
                case .swipe:
                    let dx = value.translation.width, dy = value.translation.height
                    guard abs(dx) > abs(dy) * 1.3 else { return }
                    go(to: pager.page + (dx < 0 ? 1 : -1), layout: layout)
                    Haptics.tick()
                case .tap:
                    let point = CGPoint(x: value.location.x / scale, y: value.location.y / scale)
                    guard let target = target(at: point, layout, shown) else { return }
                    // A hundredth of a second later, so that the rounding of the player never lands before a note or a bar.
                    model.player.seek(to: max(0, book.score.time(at: target) + 0.01))
                    Haptics.tick()
                case .waiting:
                    break
                }
            }
    }

    private func position(_ point: CGPoint, _ layout: NotesLayout, _ shown: (top: Int, bottom: Int)) -> Double {
        let top = point.y < layout.middle
        return layout.position(at: point, page: top ? shown.top : shown.bottom, top: top)
    }

    /// Where a tap at a point moves the song, in beats: the place under it, or the start of a note drawn within 9 points
    /// of it, so that a tap on a note plays it from its start. Nil past the last line.
    private func target(at point: CGPoint, _ layout: NotesLayout, _ shown: (top: Int, bottom: Int)) -> Double? {
        let top = point.y < layout.middle
        let row = layout.row(at: point, top: top)
        let line = (top ? shown.top : shown.bottom) * layout.linesPerPage + row
        guard line < layout.lines else { return nil }
        let first = line * layout.barsPerLine, lineStart = Double(first * Score.beatsPerBar)
        var beats = layout.beats(atX: point.x)
        var nearest: CGFloat = 9
        for bar in first ..< min(book.byBar.count, first + layout.barsPerLine) {
            for note in book.byBar[bar] {
                let place = Double((bar - first) * Score.beatsPerBar) + note.beat
                let distance = abs(layout.x(atBeats: place) - point.x)
                if distance <= nearest {
                    nearest = distance
                    beats = place
                }
            }
        }
        return min(Double(layout.bars * Score.beatsPerBar), lineStart + beats)
    }
}

/// What a finger on the page does: a tap, a swipe that turns the page, or a slide after a hold that sets a loop.
@MainActor
struct NotesTouch {
    enum Kind { case waiting, tap, swipe, loop }

    private var kind = Kind.waiting
    /// When the finger came down: the first change of a gesture with no minimum distance comes as it touches.
    private var start: Date?
    /// A finger held this long before it moves sets a loop, as on the waveform.
    static let hold = 0.3

    mutating func moved(_ value: DragGesture.Value) -> Kind {
        let start = start ?? value.time
        self.start = start
        if kind == .waiting, hypot(value.translation.width, value.translation.height) > 8 {
            kind = value.time.timeIntervalSince(start) >= Self.hold ? .loop : .swipe
            if kind == .loop { Haptics.tick() }
        }
        return kind
    }

    mutating func ended(_ value: DragGesture.Value) -> Kind {
        if kind == .waiting { kind = hypot(value.translation.width, value.translation.height) <= 8 ? .tap : .swipe }
        return kind
    }
}

/// Keeps the layout of the last size, view and score, which the page asks for on every update of the song's time.
@MainActor
final class NotesLayoutCache {
    private var key: (version: Int, view: NotesView, size: CGSize, scale: CGFloat)?
    private var last: (NotesLayout, CGFloat)?

    /// The layout of a page of `size` points, and how much larger than the Mac's it is drawn: `scale`, and larger while
    /// the same bars and lines still fit, so the lines fill a tall page instead of leaving its bottom empty. A page too
    /// short for the two lines that a layout always has is drawn smaller instead, down to 60% of `scale`, which fits the
    /// piano's grand staff on an iPhone held sideways and beside the record on an iPad.
    func layout(score: Score, version: Int, view: NotesView, size: CGSize, scale: CGFloat) -> (NotesLayout, CGFloat) {
        if let key, let last, key.version == version, key.view == view, key.size == size, key.scale == scale { return last }
        func layout(at scale: CGFloat) -> NotesLayout {
            NotesLayout(score: score, view: view, size: CGSize(width: size.width / scale, height: size.height / scale))
        }
        /// Whether every line of the page lies inside it, which `linesPerPage` doesn't promise: it is at least two.
        func fits(_ layout: NotesLayout, at scale: CGFloat) -> Bool {
            NotesLayout.margin * 2 + CGFloat(layout.linesPerPage) * layout.staff.height <= size.height / scale + 0.5
        }
        var best = (layout(at: scale), scale)
        if !fits(best.0, at: scale) {
            for step in 1 ... 20 {
                let smaller = scale * (1 - CGFloat(step) * 0.02)
                best = (layout(at: smaller), smaller)
                if fits(best.0, at: smaller) { break }
            }
        } else {
            let base = best.0
            // Up to 30% larger, in steps of 2%.
            for step in 1 ... 15 {
                let larger = scale * (1 + CGFloat(step) * 0.02)
                let candidate = layout(at: larger)
                guard candidate.barsPerLine == base.barsPerLine, candidate.linesPerPage == base.linesPerPage, fits(candidate, at: larger) else { break }
                best = (candidate, larger)
            }
        }
        key = (version, view, size, scale)
        last = best
        return best
    }
}

/// One half of a page, drawn again only when its page, the layout or the score changes.
private struct NotesHalf: View, Equatable {
    let painter: NotesPainter
    let layout: NotesLayout
    let page: Int
    let top: Bool
    let scale: CGFloat
    let version: Int
    let dark: Bool

    static func == (a: NotesHalf, b: NotesHalf) -> Bool {
        a.page == b.page && a.top == b.top && a.layout == b.layout && a.scale == b.scale && a.version == b.version && a.dark == b.dark
            && a.painter.until == b.painter.until && a.painter.from == b.painter.from
    }

    var body: some View {
        Canvas { context, size in
            let middle = layout.middle * scale
            context.clip(to: Path(top ? CGRect(x: 0, y: 0, width: size.width, height: middle)
                : CGRect(x: 0, y: middle, width: size.width, height: max(0, size.height - middle))))
            context.scaleBy(x: scale, y: scale)
            painter.draw(&context, page: page, rows: layout.rows(top: top))
        }
        .allowsHitTesting(false)
    }
}

/// The line, the bar that it plays in and the light of the notes, drawn on every frame while the song plays.
private struct NotesPlayheadCanvas: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    let painter: NotesPainter
    let shown: (top: Int, bottom: Int)
    let scale: CGFloat

    var body: some View {
        let player = model.player
        // The paused time is read here, so that a seek while paused draws the line again.
        let paused = player.time
        TimelineView(.animation(paused: !player.isPlaying)) { timeline in
            Canvas { context, _ in
                // The frame's date goes into the drawing, so that the canvas draws again on every frame.
                _ = timeline.date
                let time = player.isPlaying ? player.engine.currentTime : paused
                draw(&context, time: time)
            }
        }
        .allowsHitTesting(false)
    }

    private func draw(_ context: inout GraphicsContext, time: Double) {
        let layout = painter.layout
        let score = painter.score
        guard let spot = layout.spot(at: time, in: score) else { return }
        context.scaleBy(x: scale, y: scale)
        let dark = scheme == .dark
        let accent = NotesAccent.color(scheme)
        let inTop = spot.row < layout.topLines
        let lineOnPage = spot.page == (inTop ? shown.top : shown.bottom)
        if lineOnPage {
            // The bar under the line gets a faint wash of the accent.
            let bar = CGRect(x: layout.x0 + CGFloat(spot.slot) * layout.barWidth, y: layout.top(ofRow: spot.row) + layout.staff.linesTop - 7,
                             width: layout.barWidth, height: layout.staff.linesHeight + 14)
            context.fill(Path(roundedRect: bar, cornerRadius: 5), with: .color(accent.opacity(dark ? 0.06 : 0.05)))
        }
        let colors = NotesPainter.LightColors(glow: NotesAccent.glow(scheme), hot: NotesAccent.hot(scheme), dark: dark)
        let line = spot.page * layout.linesPerPage + spot.row
        for top in [true, false] {
            painter.drawLight(&context, page: top ? shown.top : shown.bottom, rows: layout.rows(top: top), colors: colors) { onset in
                NotesPainter.phosphor(onset, time: time, line: line, x: spot.x, layout: layout, score: score)
            }
        }
        guard lineOnPage else { return }
        let rect = CGRect(x: spot.x - 1, y: layout.top(ofRow: spot.row) + layout.staff.linesTop - 7, width: 2, height: layout.staff.linesHeight + 14)
        let band = rect.insetBy(dx: -6, dy: 0)
        context.fill(Path(roundedRect: band, cornerRadius: 6), with: .linearGradient(
            Gradient(stops: [.init(color: accent.opacity(0), location: 0), .init(color: accent.opacity(dark ? 0.32 : 0.24), location: 0.5),
                             .init(color: accent.opacity(0), location: 1)]),
            startPoint: CGPoint(x: band.minX, y: band.midY), endPoint: CGPoint(x: band.maxX, y: band.midY)))
        context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(accent))
    }
}
