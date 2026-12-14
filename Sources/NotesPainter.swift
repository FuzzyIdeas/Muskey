import SwiftUI
import UniformTypeIdentifiers

// The page of notes that the Mac's notes window and the iPhone and iPad notes screen share: where every bar, note and
// moment sits, and how tab, sheet music and the piano roll are drawn, lit and looped.

/// The formats that Save As writes the notes in.
enum NotesFormat: String, CaseIterable, Identifiable {
    case musicXML, midi, textTab

    var id: String { rawValue }

    var name: String {
        switch self {
        case .musicXML: "MusicXML"
        case .midi: "MIDI"
        case .textTab: "Text Tab"
        }
    }

    var fileExtension: String {
        switch self {
        case .musicXML: "musicxml"
        case .midi: "mid"
        case .textTab: "txt"
        }
    }

    var type: UTType {
        switch self {
        case .musicXML: UTType(filenameExtension: "musicxml") ?? .xml
        case .midi: .midi
        case .textTab: .plainText
        }
    }
}

// MARK: Layout

/// The heights inside one line of notes, which depend on the view and the stem.
struct NotesStaff: Equatable {
    let view: NotesView
    /// Tab: the strings, lowest first.
    let strings: Int
    /// Sheet: a grand staff for the piano, one staff for the rest.
    let grand: Bool
    /// Sheet with one staff: the bass clef.
    let bassClef: Bool
    /// Piano roll: the lowest and the highest pitch that get a row.
    let low: Int
    let high: Int

    static let tabGap: CGFloat = 11
    static let staffGap: CGFloat = 7
    static let rowHeight: CGFloat = 4
    /// The gap between the two staves of a grand staff.
    static let grandGap: CGFloat = 44

    init(view: NotesView, score: Score) {
        self.view = view
        strings = score.tuning.count
        grand = score.stem == .piano
        let pitches = score.notes.filter { !$0.drum }.map(\.pitch).sorted()
        let median = pitches.isEmpty ? 60 : pitches[pitches.count / 2]
        bassClef = score.stem == .bass || (score.stem != .guitar && median < 55)
        var low = pitches.first ?? 48, high = pitches.last ?? 72
        low -= 1
        high += 1
        // At least two octaves, and at most four, around the middle of the notes.
        while high - low < 24 {
            low -= 1
            high += 1
        }
        if high - low > 48 {
            low = max(low, median - 24)
            high = low + 48
        }
        self.low = low
        self.high = high
    }

    /// From the top of a line to the top of its staff lines, past the bar numbers and the notes above the staff.
    var linesTop: CGFloat {
        switch view {
        case .tab: 18
        case .sheet: 32
        case .roll: 16
        }
    }

    /// The staff lines, or the rows of the piano roll: the part that the moving line covers.
    var linesHeight: CGFloat {
        switch view {
        case .tab: Self.tabGap * CGFloat(strings - 1)
        case .sheet: grand ? Self.staffGap * 8 + Self.grandGap : Self.staffGap * 4
        case .roll: Self.rowHeight * CGFloat(high - low + 1)
        }
    }

    /// The whole line, with the room under the staff and the gap to the next line.
    var height: CGFloat {
        switch view {
        case .tab: linesTop + linesHeight + 24 + 14
        case .sheet: linesTop + linesHeight + 26 + 10
        case .roll: linesTop + linesHeight + 16
        }
    }
}

/// Where every bar, note and moment of a score sits on the pages of the notes window. A page holds as many lines as
/// fit, split into a top half and a bottom half that turn one at a time.
struct NotesLayout: Equatable {
    static let margin: CGFloat = 16

    let size: CGSize
    let staff: NotesStaff
    let barsPerLine: Int
    let linesPerPage: Int
    let topLines: Int
    let lines: Int
    let pages: Int
    let bars: Int
    /// The left of the first bar of a line, after the clef, the key signature or the names of the strings.
    let x0: CGFloat

    init(score: Score, view: NotesView, size: CGSize) {
        self.size = size
        staff = NotesStaff(view: view, score: score)
        bars = score.bars.count
        switch view {
        case .tab: x0 = 40
        case .sheet: x0 = 40 + CGFloat(Spelling(key: score.key).signature.count) * 7
        case .roll: x0 = 32
        }
        let landscape = size.width > size.height * 1.05
        let shortest: CGFloat = view == .roll ? 60 : min(420, max(96, score.busiestBarWidth))
        let fit = Int((size.width - x0 - Self.margin) / shortest)
        barsPerLine = max(1, min(landscape ? 8 : 4, fit))
        linesPerPage = max(2, Int((size.height - Self.margin * 2) / staff.height))
        topLines = (linesPerPage + 1) / 2
        lines = max(1, (bars + barsPerLine - 1) / barsPerLine)
        pages = max(1, (lines + linesPerPage - 1) / linesPerPage)
    }

    var barWidth: CGFloat { max(10, (size.width - x0 - Self.margin) / CGFloat(barsPerLine)) }

    /// The top of a line of a page, from the top of the page.
    func top(ofRow row: Int) -> CGFloat { Self.margin + CGFloat(row) * staff.height }

    /// Where the top half of the page ends and the bottom half starts.
    var middle: CGFloat { top(ofRow: topLines) - 4 }

    func rows(top: Bool) -> Range<Int> { top ? 0 ..< topLines : topLines ..< linesPerPage }

    /// The page, the line on it, the bar on the line and the x of the moment `time`.
    func spot(at time: Double, in score: Score) -> (page: Int, row: Int, slot: Int, x: CGFloat)? {
        guard let place = score.place(at: time) else { return nil }
        let line = place.bar / barsPerLine, slot = place.bar % barsPerLine
        return (line / linesPerPage, line % linesPerPage, slot, x(atBeats: (Double(slot) + place.fraction) * Double(Score.beatsPerBar)))
    }

    /// The margin that the notes keep after the bar line at the start of a bar: tab and sheet music draw their notes
    /// inside it, and the piano roll from the bar line.
    var notePad: CGFloat { staff.view == .tab ? 10 : staff.view == .sheet ? 14 : 0 }

    /// The x of a place `beats` from the start of a line, where its notes are drawn, so that the line touches each note
    /// as it starts. In the last sixteenth of a bar, the place crosses the margins at the bar line to the first place
    /// of the next bar, so that the line never jumps.
    func x(atBeats beats: Double) -> CGFloat {
        let perBar = Double(Score.beatsPerBar), last = perBar - 0.25
        let slot = min(barsPerLine - 1, max(0, Int((beats / perBar).rounded(.down))))
        let beat = min(perBar, max(0, beats - Double(slot) * perBar))
        let start = x0 + CGFloat(slot) * barWidth, pad = notePad, content = barWidth - pad * 1.6
        if beat <= last { return start + pad + CGFloat(beat / perBar) * content }
        let lastX = start + pad + CGFloat(last / perBar) * content
        let next = slot == barsPerLine - 1 ? start + barWidth : start + barWidth + pad
        return lastX + (next - lastX) * CGFloat((beat - last) / 0.25)
    }

    /// The place in beats from the start of a line at `x`, the opposite of `x(atBeats:)`. The margin before the first
    /// note of a line belongs to its start.
    func beats(atX x: CGFloat) -> Double {
        let perBar = Double(Score.beatsPerBar), last = perBar - 0.25
        let pad = notePad, content = max(1, barWidth - pad * 1.6)
        var slot = Int(((x - x0) / barWidth).rounded(.down))
        // The margin after a bar line is the end of the bar before it, which the line crosses in its last sixteenth.
        if slot > 0, slot < barsPerLine, x < x0 + CGFloat(slot) * barWidth + pad { slot -= 1 }
        slot = min(barsPerLine - 1, max(0, slot))
        let start = x0 + CGFloat(slot) * barWidth
        let lastX = start + pad + CGFloat(last / perBar) * content
        let beat: Double
        if x <= lastX {
            beat = max(0, Double((x - start - pad) / content) * perBar)
        } else {
            let next = slot == barsPerLine - 1 ? start + barWidth : start + barWidth + pad
            beat = last + min(1, Double((x - lastX) / max(1, next - lastX))) * 0.25
        }
        return Double(slot) * perBar + min(perBar - 0.001, beat)
    }

    /// The row of the half that a point is over.
    func row(at point: CGPoint, top: Bool) -> Int {
        let range = rows(top: top)
        return min(range.upperBound - 1, max(range.lowerBound, Int(((point.y - Self.margin) / staff.height).rounded(.down))))
    }

    /// The page in each half while the song is at `time`: the top half shows the next page once the song reaches the
    /// bottom half, so the eyes never wait for a turn.
    func pagesShown(at time: Double?, in score: Score) -> (top: Int, bottom: Int) {
        guard let time, let spot = spot(at: time, in: score) else { return (0, 0) }
        if spot.row < topLines { return (spot.page, spot.page) }
        return (min(pages - 1, spot.page + 1), spot.page)
    }

    /// The place in beats under a point of the half that shows `page`.
    func position(at point: CGPoint, page: Int, top: Bool) -> Double {
        let line = page * linesPerPage + row(at: point, top: top)
        return min(Double(bars * Score.beatsPerBar), Double(line * barsPerLine * Score.beatsPerBar) + beats(atX: point.x))
    }
}

// MARK: Drawing

/// The accent of the notes window: a deep, saturated amber on the dark page, and a red with a tinge of magenta on
/// paper. The honey of the HUD looked washed out on the dark page and muddy on paper.
enum NotesAccent {
    static func color(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? .oklch(0.76, 0.18, 62) : .oklch(0.58, 0.24, 16)
    }

    /// The glow around a lit note.
    static func glow(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? .oklch(0.78, 0.19, 60) : .oklch(0.7, 0.2, 16)
    }

    /// The colour that a lit note turns towards at its brightest: a bright gold on the dark page and a vivid red on
    /// paper, never a paler colour.
    static func hot(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? .oklch(0.86, 0.18, 76) : .oklch(0.6, 0.26, 20)
    }
}

/// Draws the lines of a page: tab, a staff or a piano roll.
struct NotesPainter {
    let score: Score
    let layout: NotesLayout
    let byBar: [[Score.Note]]
    let ink: Color
    let paper: Color
    let accent: Color
    /// The bars that start after this time aren't transcribed yet.
    let until: Double
    /// The bars that end before this time weren't transcribed, since only a region loop was.
    var from = 0.0

    private var staff: NotesStaff { layout.staff }

    func draw(_ context: inout GraphicsContext, page: Int, rows: Range<Int>) {
        for row in rows {
            let line = page * layout.linesPerPage + row
            let first = line * layout.barsPerLine
            guard first < score.bars.count else { break }
            let bars = first ..< min(score.bars.count, first + layout.barsPerLine)
            let top = layout.top(ofRow: row)
            rests(&context, bars: bars, top: top + staff.linesTop)
            switch staff.view {
            case .tab: tab(&context, bars: bars, top: top)
            case .sheet: sheet(&context, bars: bars, top: top)
            case .roll: roll(&context, bars: bars, top: top)
            }
        }
    }

    private func barX(_ bar: Int, _ first: Int) -> CGFloat { layout.x0 + CGFloat(bar - first) * layout.barWidth }

    /// The x of a place in a bar, inside the padding of the bar.
    private func noteX(_ bar: Int, _ first: Int, beat: Double, pad: CGFloat = 10) -> CGFloat {
        barX(bar, first) + pad + CGFloat(beat / Double(Score.beatsPerBar)) * (layout.barWidth - pad * 1.6)
    }

    private func faint(_ bar: Int) -> Bool { score.bars[bar].start > until || score.bars[bar].end <= from }

    /// A bar that stands for a run of bars without notes: the thick bar of a multi-bar rest across the middle of the
    /// lines, with short ends, and the number of bars over it.
    private func rests(_ context: inout GraphicsContext, bars: Range<Int>, top: CGFloat) {
        let middle = top + staff.linesHeight / 2
        for bar in bars {
            guard let count = score.rests[bar] else { continue }
            let inset = min(24, layout.barWidth * 0.18)
            let left = barX(bar, bars.lowerBound) + inset, right = barX(bar + 1, bars.lowerBound) - inset
            guard right > left + 8 else { continue }
            let alpha = faint(bar) ? 0.25 : 1.0
            context.fill(Path(CGRect(x: left, y: middle - 2.5, width: right - left, height: 5)), with: .color(ink.opacity(0.7 * alpha)))
            for x in [left, right] {
                context.fill(Path(CGRect(x: x - 0.75, y: middle - 7, width: 1.5, height: 14)), with: .color(ink.opacity(0.7 * alpha)))
            }
            context.draw(text("\(count)", size: 11, weight: .heavy, color: ink.opacity(0.75 * alpha)), at: CGPoint(x: (left + right) / 2, y: middle - 15))
        }
    }

    private func text(_ string: String, size: CGFloat, weight: Font.Weight = .bold, color: Color) -> Text {
        Text(string).font(.system(size: size, weight: weight, design: .rounded)).foregroundColor(color)
    }

    private func line(_ context: inout GraphicsContext, from: CGPoint, to: CGPoint, color: Color, width: CGFloat = 1) {
        var path = Path()
        path.move(to: from)
        path.addLine(to: to)
        context.stroke(path, with: .color(color), lineWidth: width)
    }

    private func barLines(_ context: inout GraphicsContext, bars: Range<Int>, top: CGFloat, bottom: CGFloat) {
        for bar in bars {
            let x = barX(bar, bars.lowerBound)
            line(&context, from: CGPoint(x: x, y: top), to: CGPoint(x: x, y: bottom), color: ink.opacity(0.42))
            context.draw(text("\(score.number(of: bar))", size: 7.5, color: ink.opacity(0.45)), at: CGPoint(x: x + 2, y: top - 9), anchor: .leading)
        }
        let end = barX(bars.upperBound, bars.lowerBound)
        line(&context, from: CGPoint(x: end, y: top), to: CGPoint(x: end, y: bottom), color: ink.opacity(0.42))
    }

    // MARK: Tab

    private func tab(_ context: inout GraphicsContext, bars: Range<Int>, top lineTop: CGFloat) {
        let gap = NotesStaff.tabGap
        let top = lineTop + staff.linesTop
        let count = staff.strings
        let bottom = top + gap * CGFloat(count - 1)
        let end = barX(bars.upperBound, bars.lowerBound)
        let names = score.tuning.map { ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"][$0 % 12] }
        // The highest string at the top, as tab is written.
        for index in 0 ..< count {
            let y = top + gap * CGFloat(index)
            line(&context, from: CGPoint(x: layout.x0 - 12, y: y), to: CGPoint(x: end, y: y), color: ink.opacity(0.3))
            context.draw(text(names[count - 1 - index], size: 7, color: ink.opacity(0.4)), at: CGPoint(x: layout.x0 - 18, y: y))
        }
        for (index, letter) in ["T", "A", "B"].enumerated() {
            context.draw(text(letter, size: 8.5, weight: .heavy, color: ink.opacity(0.55)),
                         at: CGPoint(x: 8, y: (top + bottom) / 2 + CGFloat(index - 1) * 9.5))
        }
        barLines(&context, bars: bars, top: top, bottom: bottom)
        for bar in bars {
            let notes = byBar[bar]
            let alpha = faint(bar) ? 0.25 : 1.0
            var onsets: [(x: CGFloat, length: Double, beat: Double)] = []
            for note in notes {
                guard let string = note.string, let fret = note.fret else { continue }
                let x = noteX(bar, bars.lowerBound, beat: note.beat)
                let y = top + gap * CGFloat(count - 1 - string)
                let label = "\(fret)"
                let width: CGFloat = label.count > 1 ? 13 : 9
                context.fill(Path(CGRect(x: x - width / 2, y: y - 5.5, width: width, height: 11)), with: .color(paper))
                context.draw(text(label, size: 9.5, weight: .heavy, color: ink.opacity(alpha)), at: CGPoint(x: x, y: y))
                if !onsets.contains(where: { abs($0.x - x) < 0.5 }) { onsets.append((x, note.length, note.beat)) }
            }
            rhythm(&context, onsets: onsets.sorted { $0.x < $1.x }, top: bottom + 6, alpha: alpha)
        }
    }

    /// The rhythm under the tab: a stem for each onset, beams joining the eighths and sixteenths of one beat.
    private func rhythm(_ context: inout GraphicsContext, onsets: [(x: CGFloat, length: Double, beat: Double)], top: CGFloat, alpha: Double) {
        let color = ink.opacity(0.55 * alpha)
        for onset in onsets {
            line(&context, from: CGPoint(x: onset.x, y: top), to: CGPoint(x: onset.x, y: top + (onset.length >= 2 ? 7 : 11)), color: color)
        }
        let byBeat = Dictionary(grouping: onsets.filter { $0.length <= 0.5 }) { Int($0.beat) }
        for group in byBeat.values {
            let sorted = group.sorted { $0.x < $1.x }
            guard let first = sorted.first, let last = sorted.last else { continue }
            if sorted.count > 1 {
                line(&context, from: CGPoint(x: first.x, y: top + 11), to: CGPoint(x: last.x, y: top + 11), color: color, width: 2)
                if sorted.allSatisfy({ $0.length <= 0.25 }) {
                    line(&context, from: CGPoint(x: first.x, y: top + 7.5), to: CGPoint(x: last.x, y: top + 7.5), color: color, width: 2)
                }
            } else {
                line(&context, from: CGPoint(x: first.x, y: top + 11), to: CGPoint(x: first.x + 5, y: top + 7), color: color, width: 1.5)
            }
        }
    }

    // MARK: Sheet

    /// A staff: the y of its bottom line and the step of the note on it (E4 for the treble clef, G2 for the bass).
    private struct Clef {
        let bottom: CGFloat
        let step: Int
        let bass: Bool
    }

    private func sheet(_ context: inout GraphicsContext, bars: Range<Int>, top lineTop: CGFloat) {
        let gap = NotesStaff.staffGap
        let top = lineTop + staff.linesTop
        let end = barX(bars.upperBound, bars.lowerBound)
        let clefs = clefs(top: top)
        let spelling = Spelling(key: score.key)
        for clef in clefs {
            for index in 0 ..< 5 {
                let y = clef.bottom - gap * CGFloat(index)
                line(&context, from: CGPoint(x: 8, y: y), to: CGPoint(x: end, y: y), color: ink.opacity(0.32))
            }
            clefGlyph(&context, clef)
            signature(&context, clef, spelling)
        }
        let bottom = clefs.last!.bottom
        line(&context, from: CGPoint(x: 8, y: top), to: CGPoint(x: 8, y: bottom), color: ink.opacity(0.42))
        barLines(&context, bars: bars, top: top, bottom: bottom)
        for bar in bars {
            let alpha = faint(bar) ? 0.25 : 1.0
            var shown: [Int: String] = [:]
            let groups = Dictionary(grouping: byBar[bar]) { Int(($0.beat * 4).rounded()) }
            for onset in groups.keys.sorted() {
                let x = noteX(bar, bars.lowerBound, beat: Double(onset) / 4, pad: 14)
                for (index, clef) in clefs.enumerated() {
                    let notes = groups[onset]!.filter { clefs.count == 1 || ($0.pitch >= 60) == (index == 0) }
                    guard !notes.isEmpty else { continue }
                    chord(&context, notes, x: x, clef: clef, spelling: spelling, shown: &shown, alpha: alpha)
                }
            }
        }
    }

    /// The staves of a line whose top staff line is at `top`: one, or the treble and the bass of a grand staff.
    private func clefs(top: CGFloat) -> [Clef] {
        let gap = NotesStaff.staffGap
        if staff.grand {
            return [Clef(bottom: top + gap * 4, step: 30, bass: false), Clef(bottom: top + gap * 8 + NotesStaff.grandGap, step: 18, bass: true)]
        }
        return [Clef(bottom: top + gap * 4, step: staff.bassClef ? 18 : 30, bass: staff.bassClef)]
    }

    private func clefGlyph(_ context: inout GraphicsContext, _ clef: Clef) {
        let gap = NotesStaff.staffGap
        let glyph = Text(clef.bass ? "\u{1D122}" : "\u{1D11E}").font(.custom("Apple Symbols", size: clef.bass ? gap * 4.2 : gap * 5.6)).foregroundColor(ink)
        // The treble clef curls around the G line, the second from the bottom, and the bass clef's dots sit around
        // the F line, the second from the top.
        let y = clef.bass ? clef.bottom - gap * 2.6 : clef.bottom - gap * 1.6
        context.draw(glyph, at: CGPoint(x: 21, y: y))
    }

    private func signature(_ context: inout GraphicsContext, _ clef: Clef, _ spelling: Spelling) {
        guard !spelling.signature.isEmpty else { return }
        let gap = NotesStaff.staffGap
        // The steps of the sharps and the flats on the treble clef, in the order they are added; two octaves lower on
        // the bass clef.
        let steps = spelling.flats ? [34, 37, 33, 36, 32, 35, 31] : [38, 35, 39, 36, 33, 37, 34]
        for index in spelling.signature.indices {
            let step = steps[index] - (clef.bass ? 14 : 0)
            let y = clef.bottom - CGFloat(step - clef.step) * gap / 2
            context.draw(Text(spelling.flats ? "♭" : "♯").font(.system(size: 12)).foregroundColor(ink), at: CGPoint(x: 38 + CGFloat(index) * 7, y: y))
        }
    }

    /// The notes that start together on one staff: heads, accidentals, ledger lines, one stem and the flags of the
    /// shortest note.
    /// A lit chord takes the colour of its light and glows, over the ink chord of the page; `draw` false only keeps
    /// the accidentals of the bar up to date.
    private func chord(_ context: inout GraphicsContext, _ notes: [Score.Note], x: CGFloat, clef: Clef, spelling: Spelling, shown: inout [Int: String],
                       alpha: Double, light: Light? = nil, draw: Bool = true) {
        let gap = NotesStaff.staffGap
        let color = light?.tint ?? ink.opacity(alpha)
        // Guitar and bass are written an octave above where they sound.
        let lift = score.stem == .guitar || score.stem == .bass ? 12 : 0
        let spelled = notes.map { note -> (step: Int, accidental: String?, length: Double) in
            let (step, accidental) = spelling.spell(note.pitch + lift)
            return (step, accidental, note.length)
        }
        let length = spelled.map(\.length).min() ?? 1
        let ys = spelled.map { clef.bottom - CGFloat($0.step - clef.step) * gap / 2 }
        // Notes under the middle line take a stem up on their right, the others a stem down on their left.
        let middle = clef.bottom - gap * 2
        let up = ys.isEmpty ? true : (ys.max()! + ys.min()!) / 2 > middle
        // Two notes a step apart can't share a column: the upper one of a second goes right of an up stem, the lower one
        // left of a down stem, walking away from the stem's foot so that a cluster alternates sides.
        let shift: CGFloat = 7.6
        var side = [CGFloat](repeating: 0, count: spelled.count)
        let order = spelled.indices.sorted { up ? spelled[$0].step < spelled[$1].step : spelled[$0].step > spelled[$1].step }
        for (n, index) in order.enumerated() where n > 0 {
            let before = order[n - 1]
            if abs(spelled[index].step - spelled[before].step) == 1, side[before] == 0 { side[index] = up ? shift : -shift }
        }
        let left = side.contains { $0 < 0 } ? shift : 0
        let right = side.contains { $0 > 0 } ? shift : 0
        // Accidentals from the top down, each in the first column left of the heads that has no sign within a sixth.
        var columns: [[Int]] = []
        var signs: [(index: Int, sign: String, column: Int)] = []
        for index in spelled.indices.sorted(by: { spelled[$0].step > spelled[$1].step }) {
            let note = spelled[index]
            // An accidental once per step in a bar. A note in the key, on a step that had another sign in the bar,
            // takes the key's sign again: the flat or the sharp of the signature, or a natural.
            var sign = note.accidental
            if sign == nil, shown[note.step] != nil { sign = spelling.keySign(step: note.step) }
            guard let sign, shown[note.step] != sign else { continue }
            shown[note.step] = sign
            let column = columns.firstIndex { $0.allSatisfy { abs($0 - note.step) > 5 } } ?? columns.count
            if column == columns.count { columns.append([]) }
            columns[column].append(note.step)
            signs.append((index, sign, column))
        }
        guard draw else { return }
        if let light, let low = ys.max(), let high = ys.min() {
            halo(&context, at: CGPoint(x: x, y: (low + high) / 2), radius: 10 + 7 * min(1.35, light.level) + (low - high) / 2, light: light)
        }
        for (index, note) in spelled.enumerated() {
            let y = ys[index]
            // Ledger lines under and over the staff, wide enough for a head moved to either side.
            let from = x - 7 - left, to = x + 7 + right
            if light != nil {
                // The ledger lines of a lit chord stay as the page draws them.
            } else if note.step < clef.step - 1 {
                for step in stride(from: clef.step - 2, through: note.step, by: -2) {
                    let ly = clef.bottom - CGFloat(step - clef.step) * gap / 2
                    line(&context, from: CGPoint(x: from, y: ly), to: CGPoint(x: to, y: ly), color: ink.opacity(0.45 * alpha))
                }
            } else if note.step > clef.step + 9 {
                for step in stride(from: clef.step + 10, through: note.step, by: 2) {
                    let ly = clef.bottom - CGFloat(step - clef.step) * gap / 2
                    line(&context, from: CGPoint(x: from, y: ly), to: CGPoint(x: to, y: ly), color: ink.opacity(0.45 * alpha))
                }
            }
            let hx = x + side[index]
            let head = Path(ellipseIn: CGRect(x: -4.2, y: -3.1, width: 8.4, height: 6.2))
                .applying(CGAffineTransform(rotationAngle: -0.35))
                .applying(CGAffineTransform(translationX: hx, y: y))
            if length >= 2 { context.stroke(head, with: .color(color), lineWidth: 1.3) } else { context.fill(head, with: .color(color)) }
            if [0.75, 1.5, 3].contains(length) {
                context.fill(Path(ellipseIn: CGRect(x: x + 6 + right, y: y - 1.2, width: 2.4, height: 2.4)), with: .color(color))
            }
        }
        for (index, sign, column) in signs {
            let ax = x - 10 - left - CGFloat(column) * 7
            context.draw(Text(sign).font(.system(size: 11)).foregroundColor(color), at: CGPoint(x: ax, y: ys[index]))
        }
        guard length < 4, let low = ys.max(), let high = ys.min() else { return }
        let stemX = up ? x + 3.8 : x - 3.8
        let tip = up ? high - gap * 3.5 : low + gap * 3.5
        line(&context, from: CGPoint(x: stemX, y: up ? low : high), to: CGPoint(x: stemX, y: tip), color: color, width: 1.1)
        let flags = length <= 0.25 ? 2 : length <= 0.75 && length != 0.75 ? 1 : length == 0.75 ? 1 : 0
        for index in 0 ..< flags {
            let y = tip + CGFloat(index) * (up ? 5 : -5)
            var flag = Path()
            flag.move(to: CGPoint(x: stemX, y: y))
            flag.addQuadCurve(to: CGPoint(x: stemX + 5, y: y + (up ? 10 : -10)), control: CGPoint(x: stemX + 6, y: y + (up ? 3 : -3)))
            context.stroke(flag, with: .color(color), lineWidth: 1.2)
        }
    }

    // MARK: Piano roll

    private func roll(_ context: inout GraphicsContext, bars: Range<Int>, top lineTop: CGFloat) {
        let rowHeight = NotesStaff.rowHeight
        let top = lineTop + staff.linesTop
        let rows = staff.high - staff.low + 1
        let end = barX(bars.upperBound, bars.lowerBound)
        let black: Set<Int> = [1, 3, 6, 8, 10]
        for index in 0 ..< rows {
            let pitch = staff.high - index
            let y = top + CGFloat(index) * rowHeight
            let isBlack = black.contains(pitch % 12)
            context.fill(Path(CGRect(x: 4, y: y, width: 22, height: rowHeight)),
                         with: .color(isBlack ? Color(red: 0.1, green: 0.09, blue: 0.094) : Color(red: 0.91, green: 0.89, blue: 0.85)))
            line(&context, from: CGPoint(x: 4, y: y + rowHeight), to: CGPoint(x: 26, y: y + rowHeight), color: .black.opacity(0.35), width: 0.4)
            context.fill(Path(CGRect(x: layout.x0, y: y, width: end - layout.x0, height: rowHeight)), with: .color(ink.opacity(isBlack ? 0.025 : 0.05)))
            if pitch % 12 == 0 {
                context.draw(text("C\(pitch / 12 - 1)", size: 6, color: ink.opacity(0.5)), at: CGPoint(x: layout.x0 - 3, y: y + rowHeight / 2), anchor: .trailing)
            }
        }
        let bottom = top + CGFloat(rows) * rowHeight
        for bar in bars {
            for beat in 1 ..< Score.beatsPerBar {
                let x = barX(bar, bars.lowerBound) + layout.barWidth * CGFloat(beat) / CGFloat(Score.beatsPerBar)
                line(&context, from: CGPoint(x: x, y: top), to: CGPoint(x: x, y: bottom), color: ink.opacity(0.07))
            }
        }
        barLines(&context, bars: bars, top: top, bottom: bottom)
        for bar in bars {
            let alpha = faint(bar) ? 0.25 : 1.0
            for note in byBar[bar] {
                let pitch = min(staff.high, max(staff.low, note.pitch))
                let x = barX(bar, bars.lowerBound) + layout.barWidth * CGFloat(note.beat / Double(Score.beatsPerBar))
                let width = max(3, min(end - x, layout.barWidth * CGFloat(note.length / Double(Score.beatsPerBar))) - 1.5)
                let y = top + CGFloat(staff.high - pitch) * rowHeight
                context.fill(Path(roundedRect: CGRect(x: x + 0.5, y: y + 0.4, width: width, height: rowHeight - 0.8), cornerRadius: 1.5),
                             with: .color(accent.opacity(alpha)))
            }
        }
    }

    // MARK: Note names

    /// A note under the pointer: where it is drawn, its name in the key, and in sheet music the string and the fret
    /// that the tab gives it.
    struct NamedNote: Equatable {
        let center: CGPoint
        let name: String
        var fret: String?
    }

    /// The note drawn nearest to a point of a line, if the point is on it: on its head, its fret number or its bar in
    /// the piano roll.
    func note(near point: CGPoint, page: Int, row: Int) -> NamedNote? {
        let line = page * layout.linesPerPage + row
        let first = line * layout.barsPerLine
        guard first < score.bars.count else { return nil }
        let lineTop = layout.top(ofRow: row)
        let top = lineTop + staff.linesTop
        let spelling = Spelling(key: score.key)
        let clefs = staff.view == .sheet ? clefs(top: top) : []
        let lift = score.stem == .guitar || score.stem == .bass ? 12 : 0
        var best: (distance: CGFloat, note: NamedNote)?
        for bar in first ..< min(score.bars.count, first + layout.barsPerLine) where !faint(bar) {
            for note in byBar[bar] where !note.drum {
                let center: CGPoint
                let reach: CGSize
                switch staff.view {
                case .tab:
                    guard let string = note.string else { continue }
                    center = CGPoint(x: noteX(bar, first, beat: note.beat), y: top + NotesStaff.tabGap * CGFloat(staff.strings - 1 - string))
                    reach = CGSize(width: 7, height: 5.5)
                case .sheet:
                    let clef = clefs.count == 1 || note.pitch >= 60 ? clefs[0] : clefs[1]
                    let step = spelling.spell(note.pitch + lift).step
                    center = CGPoint(x: noteX(bar, first, beat: note.beat, pad: 14), y: clef.bottom - CGFloat(step - clef.step) * NotesStaff.staffGap / 2)
                    reach = CGSize(width: 6, height: 3.5)
                case .roll:
                    let pitch = min(staff.high, max(staff.low, note.pitch))
                    let x = barX(bar, first) + layout.barWidth * CGFloat(note.beat / Double(Score.beatsPerBar))
                    let width = max(3, layout.barWidth * CGFloat(note.length / Double(Score.beatsPerBar)) - 1.5)
                    // The bar of a note is a target along its whole length, and its name shows over the pointer.
                    guard point.x >= x - 1, point.x <= x + width + 1 else { continue }
                    center = CGPoint(x: point.x, y: top + (CGFloat(staff.high - pitch) + 0.5) * NotesStaff.rowHeight)
                    reach = CGSize(width: 1, height: NotesStaff.rowHeight / 2 + 1)
                }
                let dx = abs(center.x - point.x), dy = abs(center.y - point.y)
                guard dx <= reach.width, dy <= reach.height else { continue }
                let distance = hypot(dx, dy)
                guard distance < best?.distance ?? .infinity else { continue }
                var named = NamedNote(center: center, name: spelling.name(note.pitch))
                if staff.view == .sheet, let string = note.string, let fret = note.fret {
                    named.fret = "string \(staff.strings - string) · fret \(fret)"
                }
                best = (distance, named)
            }
        }
        return best?.note
    }

    // MARK: Light

    /// A place where notes start on a line: the bar and the sixteenth as a key, the line, and the x where the playhead
    /// touches it.
    struct Onset {
        let key: Int
        let line: Int
        let x: CGFloat
    }

    /// The colours of the light: the glow around a lit note, the warm white of the brightest moment, and the scheme.
    struct LightColors {
        let glow: Color
        let hot: Color
        let dark: Bool
    }

    /// A lit note: its colour, the colour of its glow, and how lit it is, from 0 to about 1.4 in the flash.
    struct Light {
        let tint: Color
        let glow: Color
        let level: Double
        let dark: Bool
    }

    /// How far left of a note's centre the playhead touches it: about half a fret number or a note head.
    private var reach: CGFloat { staff.view == .roll ? 0 : 4 }

    /// A note lights from ink to the accent, and then towards the hot colour when it's brightest, less so on paper. A note
    /// of the piano roll is in the accent already, so it goes towards the hot colour all the way.
    private func light(_ level: Double, colors: LightColors, base: Color) -> Light? {
        guard level > 0.01 else { return nil }
        let hot = min(1, level)
        // A note reaches the full accent at half its brightness, so that the afterglow stays in colour instead of
        // passing through a pale mix with the ink for most of its fade.
        let tint = base == accent ? accent.mix(with: colors.hot, by: hot * (colors.dark ? 0.75 : 0.5))
            : hot < 0.5 ? base.mix(with: accent, by: hot / 0.5)
            : accent.mix(with: colors.hot, by: (hot - 0.5) / 0.5 * (colors.dark ? 0.6 : 0.35))
        return Light(tint: tint, glow: colors.glow, level: level, dark: colors.dark)
    }

    /// The light around a lit note, which adds to the dark page and tints the light one.
    private func halo(_ context: inout GraphicsContext, at center: CGPoint, radius: CGFloat, light: Light) {
        let alpha = (light.dark ? 0.34 : 0.3) * min(1.35, light.level)
        var glow = context
        if light.dark { glow.blendMode = .plusLighter }
        // A bright core and a soft falloff, drawn as one gradient, which is cheaper to draw on every frame than a blur.
        let gradient = Gradient(stops: [
            .init(color: light.glow.opacity(min(1, alpha * 1.8)), location: 0),
            .init(color: light.glow.opacity(alpha * 0.9), location: 0.22),
            .init(color: light.glow.opacity(alpha * 0.35), location: 0.55),
            .init(color: light.glow.opacity(0), location: 1),
        ])
        glow.fill(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)),
                  with: .radialGradient(gradient, center: center, startRadius: 0, endRadius: radius))
    }

    /// Draws the notes of a page half that the playhead lights, over the page. `level` says how lit an onset is.
    func drawLight(_ context: inout GraphicsContext, page: Int, rows: Range<Int>, colors: LightColors, level: (Onset) -> Double) {
        for row in rows {
            let line = page * layout.linesPerPage + row
            let first = line * layout.barsPerLine
            guard first < score.bars.count else { break }
            let bars = first ..< min(score.bars.count, first + layout.barsPerLine)
            let top = layout.top(ofRow: row) + staff.linesTop
            switch staff.view {
            case .tab:
                // The halos first, so that no halo lies over a lit number next to it.
                var lit: [(x: CGFloat, y: CGFloat, fret: Int, light: Light)] = []
                for bar in bars {
                    for note in byBar[bar] {
                        guard let string = note.string, let fret = note.fret else { continue }
                        let x = noteX(bar, bars.lowerBound, beat: note.beat)
                        let onset = Onset(key: bar * 64 + Int((note.beat * 4).rounded()), line: line, x: x - reach)
                        guard let light = light(level(onset), colors: colors, base: ink) else { continue }
                        lit.append((x, top + NotesStaff.tabGap * CGFloat(staff.strings - 1 - string), fret, light))
                    }
                }
                for note in lit {
                    halo(&context, at: CGPoint(x: note.x, y: note.y), radius: 9 + 7 * min(1.35, note.light.level), light: note.light)
                }
                for note in lit {
                    context.draw(text("\(note.fret)", size: 9.5, weight: .heavy, color: note.light.tint), at: CGPoint(x: note.x, y: note.y))
                }
            case .sheet:
                let clefs = clefs(top: top)
                let spelling = Spelling(key: score.key)
                for bar in bars {
                    let groups = Dictionary(grouping: byBar[bar]) { Int(($0.beat * 4).rounded()) }
                    let places = groups.keys.sorted()
                    let lights = places.map { place in
                        light(level(Onset(key: bar * 64 + place, line: line, x: noteX(bar, bars.lowerBound, beat: Double(place) / 4, pad: 14) - reach)),
                              colors: colors, base: ink)
                    }
                    // A bar with nothing lit is skipped; in a lit bar every chord runs, for the accidentals of the bar.
                    guard lights.contains(where: { $0 != nil }) else { continue }
                    var shown: [Int: String] = [:]
                    for (place, light) in zip(places, lights) {
                        let x = noteX(bar, bars.lowerBound, beat: Double(place) / 4, pad: 14)
                        for (index, clef) in clefs.enumerated() {
                            let notes = groups[place]!.filter { clefs.count == 1 || ($0.pitch >= 60) == (index == 0) }
                            guard !notes.isEmpty else { continue }
                            chord(&context, notes, x: x, clef: clef, spelling: spelling, shown: &shown, alpha: 1, light: light, draw: light != nil)
                        }
                    }
                }
            case .roll:
                let rowHeight = NotesStaff.rowHeight
                let end = barX(bars.upperBound, bars.lowerBound)
                for bar in bars {
                    for note in byBar[bar] {
                        let x = barX(bar, bars.lowerBound) + layout.barWidth * CGFloat(note.beat / Double(Score.beatsPerBar))
                        let onset = Onset(key: bar * 64 + Int((note.beat * 4).rounded()), line: line, x: x)
                        guard let light = light(level(onset), colors: colors, base: accent) else { continue }
                        let pitch = min(staff.high, max(staff.low, note.pitch))
                        let width = max(3, min(end - x, layout.barWidth * CGFloat(note.length / Double(Score.beatsPerBar))) - 1.5)
                        let rect = CGRect(x: x + 0.5, y: top + CGFloat(staff.high - pitch) * rowHeight + 0.4, width: width, height: rowHeight - 0.8)
                        halo(&context, at: CGPoint(x: rect.minX + min(rect.width / 2, 8), y: rect.midY), radius: 8 + 6 * min(1.35, light.level), light: light)
                        context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(light.tint))
                    }
                }
            }
        }
    }

    // MARK: Overlays

    /// The x of an edge of a region at `position` beats on `line`: on the bar line at the start of a bar, and elsewhere
    /// between the notes at that position and the sixteenth before them, so that the edge never crosses a fret number or
    /// a note head. Notes of the piano roll start where their place is, so the edge sits there.
    private func edgeX(_ position: Double, line: Int) -> CGFloat {
        let first = line * layout.barsPerLine
        let inLine = position - Double(first * Score.beatsPerBar)
        let bar = Int((inLine / Double(Score.beatsPerBar) + 0.0001).rounded(.down))
        let beat = max(0, inLine - Double(bar * Score.beatsPerBar))
        let start = barX(first + bar, first)
        guard beat > 0.001 else { return start }
        // A place between the sixteenths, like the end of a drag that is still going, has its edge right there.
        guard abs(beat * 4 - (beat * 4).rounded()) < 0.01 else { return layout.x(atBeats: inLine) }
        switch staff.view {
        case .roll:
            return start + layout.barWidth * CGFloat(beat / Double(Score.beatsPerBar))
        case .tab, .sheet:
            let pad: CGFloat = staff.view == .tab ? 10 : 14
            let sixteenth = (layout.barWidth - pad * 1.6) / CGFloat(Score.beatsPerBar * 4)
            return noteX(first + bar, first, beat: beat, pad: pad) - max(sixteenth / 2, staff.view == .tab ? 7 : 8)
        }
    }

    /// The rectangles of a region from `start` to `end` in beats on the lines of a page half.
    func region(from start: Double, to end: Double, page: Int, rows: Range<Int>) -> [CGRect] {
        var rects: [CGRect] = []
        let perLine = Double(layout.barsPerLine * Score.beatsPerBar)
        for row in rows {
            let line = page * layout.linesPerPage + row
            let lineStart = Double(line) * perLine, lineEnd = lineStart + perLine
            let from = max(start, lineStart), to = min(end, lineEnd)
            guard to > from else { continue }
            let top = layout.top(ofRow: row) + staff.linesTop - 8
            let left = edgeX(from, line: line), right = edgeX(to, line: line)
            rects.append(CGRect(x: left, y: top, width: max(0, right - left), height: staff.linesHeight + 16))
        }
        return rects
    }
}

extension NotesPainter {
    /// How lit an onset is with the playhead at `x` on `line`: a faint warm-up over the last seventh of a bar before
    /// the touch, then the flash and the afterglow, timed from the moment that the playhead touched it.
    static func phosphor(_ onset: NotesPainter.Onset, time: Double, line: Int, x: CGFloat, layout: NotesLayout, score: Score) -> Double {
        guard onset.line < line || (onset.line == line && onset.x <= x) else {
            guard onset.line == line else { return 0 }
            let span = layout.barWidth * 0.14, distance = onset.x - x
            return distance < span ? 0.16 * pow(1 - distance / span, 3) : 0
        }
        let beats = Double(onset.line * layout.barsPerLine * Score.beatsPerBar) + layout.beats(atX: onset.x)
        let age = time - score.time(at: beats)
        guard age >= 0, age < 5 else { return 0 }
        return exp(-age / 1.1) * (1 + 0.45 * exp(-age / 0.09))
    }
}
