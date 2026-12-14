import SwiftUI

/// The song's chords over its bars, on pages that turn like the notes' pages, with a guitar chord diagram for each chord
/// of the song above them. The chords are the ones that the Mac shows over the lyrics: read from the song's file, fitted
/// to its key, moved with the key change and down by the capo.
struct NotesChords: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    let book: NotesBook
    let scale: CGFloat
    let pager: NotesPager
    @State private var touch = NotesTouch()
    @State private var asked: (page: Int, at: Date)?

    var body: some View {
        switch book.chordsState {
        case .finding:
            NotesEmptyCard(title: "Finding chords", working: true)
        case .notCopied:
            NotesEmptyCard(title: "No chords", pill: "Not copied yet")
        case .none:
            NotesEmptyCard(title: "No chords")
        case .ready:
            chart
        }
    }

    private var chart: some View {
        let chords = book.chords
        let move = book.chordMove
        let time = model.player.time
        let current = chords.last { $0.time <= time + 0.05 }
        return VStack(spacing: 4) {
            ChordDiagramRow(chords: chords, move: move, current: current.map { ChordName(root: $0.root + move, minor: $0.minor) })
                .padding(.top, 2)
            GeometryReader { space in
                let size = CGSize(width: space.size.width / scale, height: space.size.height / scale)
                let layout = ChordsLayout(score: book.fullScore, size: size)
                let shown = shown(layout, time: time)
                let painter = ChordsPainter(layout: layout, score: book.fullScore, chords: chords, move: move, ink: NotesColors.ink(scheme),
                                            accent: NotesAccent.color(scheme))
                ZStack(alignment: .topLeading) {
                    ForEach([true, false], id: \.self) { top in
                        let page = top ? shown.top : shown.bottom
                        Canvas { context, size in
                            let middle = layout.middle * scale
                            context.clip(to: Path(top ? CGRect(x: 0, y: 0, width: size.width, height: middle)
                                : CGRect(x: 0, y: middle, width: size.width, height: max(0, size.height - middle))))
                            context.scaleBy(x: scale, y: scale)
                            painter.draw(&context, page: page, rows: layout.rows(top: top))
                        }
                        .id("\(top)-\(page)-\(move)-\(layout.barsPerLine)")
                        .transition(.opacity)
                    }
                    ChordsPlayhead(painter: painter, shown: shown, scale: scale)
                }
                .animation(.easeInOut(duration: 0.28), value: shown.top)
                .animation(.easeInOut(duration: 0.28), value: shown.bottom)
                .contentShape(Rectangle())
                .notesPageElement(.chords, pager: pager)
                .gesture(gesture(layout, shown: shown))
                .onChange(of: shown.bottom, initial: true) { pager.page = shown.bottom }
                .onChange(of: layout.pages, initial: true) {
                    pager.count = layout.pages
                    pager.go = { page in go(to: page, layout: layout) }
                }
            }
            .clipped()
        }
    }

    private func shown(_ layout: ChordsLayout, time: Double) -> (top: Int, bottom: Int) {
        let pages = layout.pagesShown(at: time)
        if let asked, Date().timeIntervalSince(asked.at) < 1.5, pages.bottom != asked.page { return (asked.page, asked.page) }
        return pages
    }

    private func go(to page: Int, layout: ChordsLayout) {
        guard page >= 0, page < layout.pages else { return }
        asked = (page, Date())
        model.player.seek(to: book.fullScore.time(at: Double(page * layout.linesPerPage * layout.barsPerLine * Score.beatsPerBar)) + 0.01)
    }

    /// A tap plays from the chord under it, or from the place under it; a swipe turns the page.
    private func gesture(_ layout: ChordsLayout, shown: (top: Int, bottom: Int)) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in _ = touch.moved(value) }
            .onEnded { value in
                defer { touch = NotesTouch() }
                switch touch.ended(value) {
                case .swipe, .loop:
                    let dx = value.translation.width, dy = value.translation.height
                    guard abs(dx) > abs(dy) * 1.3 else { return }
                    go(to: pager.page + (dx < 0 ? 1 : -1), layout: layout)
                    Haptics.tick()
                case .tap:
                    let point = CGPoint(x: value.location.x / scale, y: value.location.y / scale)
                    guard let beats = layout.position(at: point, shown: shown) else { return }
                    var time = book.fullScore.time(at: beats)
                    // A tap near a chord plays from the chord.
                    if let near = book.chords.min(by: { abs($0.time - time) < abs($1.time - time) }), abs(near.time - time) < 60 / book.bpm * 0.6 {
                        time = near.time
                    }
                    model.player.seek(to: max(0, time + 0.01))
                    Haptics.tick()
                case .waiting:
                    break
                }
            }
    }
}

/// Where the bars of the Chords view sit: a few bars a line, and pages of lines split into halves that turn one at a time,
/// as the notes' pages do.
struct ChordsLayout: Equatable {
    static let margin: CGFloat = 12
    static let lineHeight: CGFloat = 54
    static let pad: CGFloat = 8

    let size: CGSize
    let barsPerLine: Int
    let linesPerPage: Int
    let topLines: Int
    let lines: Int
    let pages: Int
    let bars: Int
    let beats: [Double]

    init(score: Score, size: CGSize) {
        self.size = size
        bars = score.bars.count
        beats = score.beats
        let landscape = size.width > size.height * 1.05
        barsPerLine = max(1, min(landscape ? 8 : 4, Int((size.width - Self.margin * 2) / 66)))
        linesPerPage = max(2, Int((size.height - Self.margin * 2) / Self.lineHeight))
        topLines = (linesPerPage + 1) / 2
        lines = max(1, (bars + barsPerLine - 1) / barsPerLine)
        pages = max(1, (lines + linesPerPage - 1) / linesPerPage)
    }

    var barWidth: CGFloat { (size.width - Self.margin * 2) / CGFloat(barsPerLine) }
    func top(ofRow row: Int) -> CGFloat { Self.margin + CGFloat(row) * Self.lineHeight }
    var middle: CGFloat { top(ofRow: topLines) - 4 }
    func rows(top: Bool) -> Range<Int> { top ? 0 ..< topLines : topLines ..< linesPerPage }

    /// The x of a place `beats` into a bar that starts at `barX`.
    func x(bar barX: CGFloat, beat: Double) -> CGFloat {
        barX + Self.pad + CGFloat(beat / Double(Score.beatsPerBar)) * (barWidth - Self.pad * 1.6)
    }

    func barX(slot: Int) -> CGFloat { Self.margin + CGFloat(slot) * barWidth }

    /// The page, the line on it, the bar's slot on the line and the x of the moment `time`.
    func spot(at time: Double) -> (page: Int, row: Int, slot: Int, x: CGFloat)? {
        let position = Score.position(of: time, in: beats)
        guard position >= 0 else { return nil }
        let bar = Int(position) / Score.beatsPerBar
        guard bar < bars else { return nil }
        let line = bar / barsPerLine, slot = bar % barsPerLine
        return (line / linesPerPage, line % linesPerPage, slot, x(bar: barX(slot: slot), beat: position - Double(bar * Score.beatsPerBar)))
    }

    func pagesShown(at time: Double) -> (top: Int, bottom: Int) {
        guard let spot = spot(at: time) else { return (0, 0) }
        if spot.row < topLines { return (spot.page, spot.page) }
        return (min(pages - 1, spot.page + 1), spot.page)
    }

    /// The place in beats under a point, nil past the last bar.
    func position(at point: CGPoint, shown: (top: Int, bottom: Int)) -> Double? {
        let top = point.y < middle
        let range = rows(top: top)
        let row = min(range.upperBound - 1, max(range.lowerBound, Int(((point.y - Self.margin) / Self.lineHeight).rounded(.down))))
        let line = (top ? shown.top : shown.bottom) * linesPerPage + row
        let slot = min(barsPerLine - 1, max(0, Int(((point.x - Self.margin) / barWidth).rounded(.down))))
        let bar = line * barsPerLine + slot
        guard bar < bars else { return nil }
        let beat = Double((point.x - barX(slot: slot) - Self.pad) / max(1, barWidth - Self.pad * 1.6)) * Double(Score.beatsPerBar)
        return Double(bar * Score.beatsPerBar) + min(Double(Score.beatsPerBar) - 0.01, max(0, beat))
    }
}

/// Draws the lines of the Chords view: the bars with their numbers and beats, and each chord at the beat where it starts.
/// A bar where no chord starts shows the chord that still plays, faint.
struct ChordsPainter {
    let layout: ChordsLayout
    let score: Score
    let chords: [ChordMark]
    let move: Int
    let ink: Color
    let accent: Color

    /// The chords that start in each bar, with their beats, and the chord that plays at the start of each bar.
    private var placed: (starts: [Int: [(beat: Double, chord: ChordMark)]], held: [Int: ChordMark]) {
        var starts: [Int: [(beat: Double, chord: ChordMark)]] = [:]
        for chord in chords {
            let position = Score.position(of: chord.time, in: score.beats)
            guard position >= 0 else { continue }
            let bar = Int(position) / Score.beatsPerBar
            // Rounded to half a beat, so two chords that are heard a moment apart don't overlap.
            let beat = ((position - Double(bar * Score.beatsPerBar)) * 2).rounded() / 2
            starts[bar, default: []].append((min(3.5, beat), chord))
        }
        var held: [Int: ChordMark] = [:]
        var playing: ChordMark?
        for bar in 0 ..< layout.bars {
            if let playing, starts[bar]?.first?.beat != 0 { held[bar] = playing }
            if let last = starts[bar]?.last?.chord { playing = last }
        }
        return (starts, held)
    }

    func name(_ chord: ChordMark) -> String { chord.name(moved: move) }

    func draw(_ context: inout GraphicsContext, page: Int, rows: Range<Int>) {
        let (starts, held) = placed
        for row in rows {
            let line = page * layout.linesPerPage + row
            let first = line * layout.barsPerLine
            guard first < layout.bars else { break }
            let top = layout.top(ofRow: row)
            let baseline = top + 30
            for bar in first ..< min(layout.bars, first + layout.barsPerLine) {
                let x = layout.barX(slot: bar - first)
                stroke(&context, from: CGPoint(x: x, y: top + 12), to: CGPoint(x: x, y: top + 44), color: ink.opacity(0.3))
                context.draw(text("\(bar + 1)", size: 8, weight: .bold, color: ink.opacity(0.42)), at: CGPoint(x: x + 3, y: top + 7), anchor: .leading)
                for beat in 0 ..< Score.beatsPerBar {
                    let bx = layout.x(bar: x, beat: Double(beat))
                    stroke(&context, from: CGPoint(x: bx, y: top + 41), to: CGPoint(x: bx, y: top + 44), color: ink.opacity(beat == 0 ? 0.3 : 0.16))
                }
                if let chord = held[bar] {
                    context.draw(text(name(chord), size: 15, weight: .bold, color: ink.opacity(0.28)), at: CGPoint(x: layout.x(bar: x, beat: 0), y: baseline), anchor: .leading)
                }
                for (beat, chord) in starts[bar] ?? [] {
                    context.draw(text(name(chord), size: 17, weight: .heavy, color: ink), at: CGPoint(x: layout.x(bar: x, beat: beat), y: baseline), anchor: .leading)
                }
            }
            let end = layout.barX(slot: min(layout.barsPerLine, layout.bars - first))
            stroke(&context, from: CGPoint(x: end, y: top + 12), to: CGPoint(x: end, y: top + 44), color: ink.opacity(0.3))
        }
    }

    /// The chord that plays at `time`, where it is drawn, and how long ago it started.
    func current(at time: Double, page: Int, rows: Range<Int>) -> (point: CGPoint, name: String, age: Double)? {
        guard let chord = chords.last(where: { $0.time <= time + 0.02 }) else { return nil }
        let position = Score.position(of: chord.time, in: score.beats)
        let bar = Int(position) / Score.beatsPerBar
        let line = bar / layout.barsPerLine, row = line % layout.linesPerPage
        guard line / layout.linesPerPage == page, rows.contains(row) else { return nil }
        let beat = min(3.5, ((position - Double(bar * Score.beatsPerBar)) * 2).rounded() / 2)
        let x = layout.x(bar: layout.barX(slot: bar % layout.barsPerLine), beat: beat)
        return (CGPoint(x: x, y: layout.top(ofRow: row) + 30), name(chord), time - chord.time)
    }

    func text(_ string: String, size: CGFloat, weight: Font.Weight, color: Color) -> Text {
        Text(string).font(.system(size: size, weight: weight, design: .rounded)).foregroundColor(color)
    }

    private func stroke(_ context: inout GraphicsContext, from: CGPoint, to: CGPoint, color: Color) {
        var path = Path()
        path.move(to: from)
        path.addLine(to: to)
        context.stroke(path, with: .color(color), lineWidth: 1)
    }
}

/// The line through the bars and the chord that plays, lit like the notes: a flash as it starts and an afterglow, then
/// the accent until the next chord.
private struct ChordsPlayhead: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    let painter: ChordsPainter
    let shown: (top: Int, bottom: Int)
    let scale: CGFloat

    var body: some View {
        let player = model.player
        let paused = player.time
        TimelineView(.animation(paused: !player.isPlaying)) { timeline in
            Canvas { context, _ in
                _ = timeline.date
                draw(&context, time: player.isPlaying ? player.engine.currentTime : paused)
            }
        }
        .allowsHitTesting(false)
    }

    private func draw(_ context: inout GraphicsContext, time: Double) {
        let layout = painter.layout
        context.scaleBy(x: scale, y: scale)
        let dark = scheme == .dark
        let accent = NotesAccent.color(scheme)
        for top in [true, false] {
            guard let lit = painter.current(at: time, page: top ? shown.top : shown.bottom, rows: layout.rows(top: top)) else { continue }
            let flash = lit.age < 5 ? exp(-lit.age / 1.1) * (1 + 0.45 * exp(-lit.age / 0.09)) : 0
            let label = painter.text(lit.name, size: 17, weight: .heavy, color: accent.mix(with: NotesAccent.hot(scheme), by: min(1, flash) * (dark ? 0.7 : 0.4)))
            let resolved = context.resolve(label)
            let width = resolved.measure(in: CGSize(width: 200, height: 40)).width
            let center = CGPoint(x: lit.point.x + width / 2, y: lit.point.y)
            let radius = width / 2 + 12 + 8 * min(1.35, flash)
            var glow = context
            if dark { glow.blendMode = .plusLighter }
            let alpha = (dark ? 0.3 : 0.24) * (0.35 + min(1.35, flash))
            glow.fill(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius * 0.7, width: radius * 2, height: radius * 1.4)),
                      with: .radialGradient(Gradient(colors: [NotesAccent.glow(scheme).opacity(alpha), NotesAccent.glow(scheme).opacity(0)]),
                                            center: center, startRadius: 0, endRadius: radius))
            context.draw(resolved, at: lit.point, anchor: .leading)
        }
        guard let spot = layout.spot(at: time) else { return }
        let inTop = spot.row < layout.topLines
        guard spot.page == (inTop ? shown.top : shown.bottom) else { return }
        let top = layout.top(ofRow: spot.row)
        let rect = CGRect(x: spot.x - 1, y: top + 12, width: 2, height: 32)
        context.fill(Path(roundedRect: rect.insetBy(dx: -6, dy: 0), cornerRadius: 6), with: .linearGradient(
            Gradient(stops: [.init(color: accent.opacity(0), location: 0), .init(color: accent.opacity(dark ? 0.32 : 0.24), location: 0.5),
                             .init(color: accent.opacity(0), location: 1)]),
            startPoint: CGPoint(x: rect.minX - 6, y: rect.midY), endPoint: CGPoint(x: rect.maxX + 6, y: rect.midY)))
        context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(accent))
    }
}

// MARK: Diagrams

/// A chord by its root and mode, as the diagrams name and finger it.
struct ChordName: Hashable {
    let root: Int
    let minor: Bool

    init(root: Int, minor: Bool) {
        self.root = ((root % 12) + 12) % 12
        self.minor = minor
    }

    var short: String { DetectedKey(pitchClass: root, minor: minor).tonic + (minor ? "m" : "") }
    var spoken: String { DetectedKey(pitchClass: root, minor: minor).name }
}

/// The guitar shape of a chord: the fret on each string from the low E, -1 for a string that isn't played, and the fret
/// that a finger holds across the strings.
struct ChordShape: Equatable {
    let frets: [Int]
    let barre: Int?

    /// Open shapes where they exist, and the E and A barre shapes for the rest, as chord books write them.
    static func of(_ chord: ChordName) -> ChordShape {
        let major: [(frets: [Int], barre: Int?)] = [
            ([-1, 3, 2, 0, 1, 0], nil), ([-1, 4, 6, 6, 6, 4], 4), ([-1, -1, 0, 2, 3, 2], nil), ([-1, 6, 8, 8, 8, 6], 6),
            ([0, 2, 2, 1, 0, 0], nil), ([1, 3, 3, 2, 1, 1], 1), ([2, 4, 4, 3, 2, 2], 2), ([3, 2, 0, 0, 0, 3], nil),
            ([4, 6, 6, 5, 4, 4], 4), ([-1, 0, 2, 2, 2, 0], nil), ([-1, 1, 3, 3, 3, 1], 1), ([-1, 2, 4, 4, 4, 2], 2),
        ]
        let minor: [(frets: [Int], barre: Int?)] = [
            ([-1, 3, 5, 5, 4, 3], 3), ([-1, 4, 6, 6, 5, 4], 4), ([-1, -1, 0, 2, 3, 1], nil), ([-1, 6, 8, 8, 7, 6], 6),
            ([0, 2, 2, 0, 0, 0], nil), ([1, 3, 3, 1, 1, 1], 1), ([2, 4, 4, 2, 2, 2], 2), ([3, 5, 5, 3, 3, 3], 3),
            ([4, 6, 6, 4, 4, 4], 4), ([-1, 0, 2, 2, 1, 0], nil), ([-1, 1, 3, 3, 2, 1], 1), ([-1, 2, 4, 4, 3, 2], 2),
        ]
        let shape = (chord.minor ? minor : major)[chord.root]
        return ChordShape(frets: shape.frets, barre: shape.barre)
    }

    /// The first fret that the diagram shows: 1 with the nut for shapes near it, the barre's fret higher up.
    var base: Int {
        let fretted = frets.filter { $0 > 0 }
        guard let high = fretted.max(), high > 4 else { return 1 }
        return fretted.min() ?? 1
    }
}

/// The diagrams of the song's chords in the order that they first play, the one that plays now in the accent.
private struct ChordDiagramRow: View {
    let chords: [ChordMark]
    let move: Int
    let current: ChordName?

    var body: some View {
        let names = chords.reduce(into: [ChordName]()) { list, chord in
            let name = ChordName(root: chord.root + move, minor: chord.minor)
            if !list.contains(name) { list.append(name) }
        }
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                ForEach(names, id: \.self) { name in
                    ChordDiagram(chord: name, lit: name == current)
                }
            }
            .padding(.horizontal, 12)
        }
        .scrollIndicators(.hidden)
        .frame(height: 88)
        .accessibilityIdentifier("chordDiagrams")
    }
}

/// One chord's box: the name over six strings and five frets, a dot on each fretted string, a bar for a barre, ○ over
/// open strings and × over strings that aren't played, and the first fret beside a box that starts above the nut.
struct ChordDiagram: View {
    @Environment(\.colorScheme) private var scheme
    let chord: ChordName
    let lit: Bool

    var body: some View {
        let shape = ChordShape.of(chord)
        let accent = NotesAccent.color(scheme)
        let ink = NotesColors.ink(scheme)
        VStack(spacing: 2) {
            Text(chord.short)
                .font(Theme.font(13, .heavy))
                .foregroundStyle(lit ? accent : ink)
            Canvas { context, size in
                draw(&context, size: size, shape: shape, color: lit ? accent : ink)
            }
            .frame(width: 50, height: 64)
        }
        .padding(.vertical, 2)
        .padding(.horizontal, 2)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(accent.opacity(lit ? 0.1 : 0)))
        .animation(.easeOut(duration: 0.2), value: lit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(chord.spoken)
    }

    private func draw(_ context: inout GraphicsContext, size: CGSize, shape: ChordShape, color: Color) {
        let left: CGFloat = 12, right: CGFloat = 4, top: CGFloat = 12, bottom: CGFloat = 4
        let gap = (size.width - left - right) / 5
        let fretGap = (size.height - top - bottom) / 5
        let base = shape.base
        func line(_ from: CGPoint, _ to: CGPoint, width: CGFloat, opacity: Double) {
            var path = Path()
            path.move(to: from)
            path.addLine(to: to)
            context.stroke(path, with: .color(color.opacity(opacity)), lineWidth: width)
        }
        for string in 0 ..< 6 {
            let x = left + CGFloat(string) * gap
            line(CGPoint(x: x, y: top), CGPoint(x: x, y: size.height - bottom), width: 1, opacity: 0.5)
        }
        for fret in 0 ... 5 {
            let y = top + CGFloat(fret) * fretGap
            line(CGPoint(x: left, y: y), CGPoint(x: size.width - right, y: y), width: fret == 0 && base == 1 ? 3 : 1, opacity: fret == 0 && base == 1 ? 0.9 : 0.4)
        }
        if base > 1 {
            context.draw(Text("\(base)fr").font(.system(size: 8, weight: .bold, design: .rounded)).foregroundColor(color.opacity(0.7)),
                         at: CGPoint(x: left - 3, y: top + fretGap / 2), anchor: .trailing)
        }
        if let barre = shape.barre, let first = shape.frets.firstIndex(of: barre), let last = shape.frets.lastIndex(of: barre) {
            let y = top + (CGFloat(barre - base) + 0.5) * fretGap
            let rect = CGRect(x: left + CGFloat(first) * gap - 3.5, y: y - 3.5, width: CGFloat(last - first) * gap + 7, height: 7)
            context.fill(Path(roundedRect: rect, cornerRadius: 3.5), with: .color(color))
        }
        for (string, fret) in shape.frets.enumerated() {
            let x = left + CGFloat(string) * gap
            switch fret {
            case -1:
                context.draw(Text("×").font(.system(size: 9, weight: .bold, design: .rounded)).foregroundColor(color.opacity(0.6)), at: CGPoint(x: x, y: top - 6))
            case 0:
                context.stroke(Path(ellipseIn: CGRect(x: x - 2.5, y: top - 8.5, width: 5, height: 5)), with: .color(color.opacity(0.7)), lineWidth: 1)
            default:
                guard fret != shape.barre else { continue }
                let y = top + (CGFloat(fret - base) + 0.5) * fretGap
                context.fill(Path(ellipseIn: CGRect(x: x - 3.5, y: y - 3.5, width: 7, height: 7)), with: .color(color))
            }
        }
    }
}
