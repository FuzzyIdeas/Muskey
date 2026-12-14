import SwiftUI

/// The transcribed notes as a piano roll that moves under a fixed line while the song plays, the Piano roll view of the
/// notes screen. A tap seeks to the moment under it; holding, then sliding sets a region loop that covers every note it
/// cuts, as on the pages of tab and sheet music.
struct NotesRoll: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.padPlayer) private var pad
    let book: NotesBook
    let pager: NotesPager
    @State private var touch = NotesTouch()
    /// The loop that a slide is setting, in seconds of the song.
    @State private var dragged: (from: Double, to: Double)?

    /// Points per second of the song on an iPhone. A wider iPad card moves faster, so the same few seconds fill it.
    private static let speed: CGFloat = 90
    /// The tallest row of a pitch: 16 points on an iPhone, and more on an iPad, whose card is as tall as its rows.
    private static let phoneRow: CGFloat = 16
    private static let padRow: CGFloat = 24
    private static let top: CGFloat = 14
    private static let bottom: CGFloat = 12

    private func speed(width: CGFloat) -> CGFloat {
        pad == nil ? Self.speed : max(Self.speed, ((width - Self.labels) / 6).rounded())
    }
    /// Where the moving line sits, as a share of the width.
    private static let line: CGFloat = 0.3
    private static let labels: CGFloat = 30

    /// The notes moved by the key change, as the pages show them.
    private var notes: [Note] {
        book.sheet.notes.map { Note(pitch: $0.pitch + book.shift, start: $0.start, duration: $0.duration, velocity: $0.velocity) }
    }

    var body: some View {
        let notes = notes
        let low = (notes.map(\.pitch).min() ?? 60) - 2
        let high = (notes.map(\.pitch).max() ?? 72) + 2
        let player = model.player
        GeometryReader { space in
            let paused = player.time
            TimelineView(.animation(paused: !player.isPlaying)) { timeline in
                Canvas { context, size in
                    _ = timeline.date
                    draw(in: &context, size: size, notes: notes, now: player.isPlaying ? player.engine.currentTime : paused, low: low, high: high)
                }
            }
            .contentShape(Rectangle())
            .gesture(gesture(width: space.size.width))
        }
        .notesPageElement(.roll, pager: pager)
        .onAppear {
            pager.count = 1
            pager.page = 0
            pager.go = { _ in }
        }
    }

    /// The song's time under an x, from the time at the line.
    private func time(atX x: CGFloat, width: CGFloat) -> Double {
        let lineX = Self.labels + (width - Self.labels) * Self.line
        return model.player.engine.currentTime + Double((x - lineX) / speed(width: width))
    }

    private func gesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if touch.moved(value) == .loop {
                    dragged = (time(atX: value.startLocation.x, width: width), time(atX: value.location.x, width: width))
                }
            }
            .onEnded { value in
                defer {
                    dragged = nil
                    touch = NotesTouch()
                }
                switch touch.ended(value) {
                case .tap:
                    model.player.seek(to: max(0, time(atX: value.location.x, width: width)))
                    Haptics.tick()
                case .loop:
                    guard let dragged, abs(dragged.to - dragged.from) >= 0.15 else { return }
                    let score = book.fullScore
                    let beats = score.encompassing(from: Score.position(of: min(dragged.from, dragged.to), in: score.beats),
                                                   to: Score.position(of: max(dragged.from, dragged.to), in: score.beats))
                    model.player.setLoop(score.time(at: beats.start) ... score.time(at: beats.end))
                    Haptics.tap()
                case .swipe, .waiting:
                    break
                }
            }
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, notes: [Note], now: TimeInterval, low: Int, high: Int) {
        let rows = max(1, high - low + 1)
        let top = Self.top
        let bottom = Self.bottom
        let speed = speed(width: size.width)
        let rowHeight = min(pad == nil ? Self.phoneRow : Self.padRow, (size.height - top - bottom) / CGFloat(rows))
        let rollTop = top + max(0, (size.height - top - bottom - rowHeight * CGFloat(rows)) / 2)
        let left = Self.labels
        let lineX = left + (size.width - left) * Self.line
        func y(of pitch: Int) -> CGFloat { rollTop + CGFloat(high - pitch) * rowHeight }

        // The rows of the black keys are darker, like the keys of a piano on its side. On the wide iPad card they fade
        // away from the line, so the card reads as notes rather than as grey stripes.
        let stripe: GraphicsContext.Shading = pad == nil ? .color(Theme.ink.opacity(0.045)) : .linearGradient(
            Gradient(stops: [.init(color: Theme.ink.opacity(0.012), location: 0),
                             .init(color: Theme.ink.opacity(0.04), location: Self.line),
                             .init(color: Theme.ink.opacity(0.008), location: 1)]),
            startPoint: CGPoint(x: left, y: 0), endPoint: CGPoint(x: size.width, y: 0))
        for pitch in low ... high {
            let black = [1, 3, 6, 8, 10].contains(((pitch % 12) + 12) % 12)
            let rect = CGRect(x: left, y: y(of: pitch), width: size.width - left, height: rowHeight)
            if black { context.fill(Path(rect), with: stripe) }
            if pitch % 12 == 0 {
                var divider = Path()
                divider.move(to: CGPoint(x: left, y: rect.maxY))
                divider.addLine(to: CGPoint(x: size.width, y: rect.maxY))
                context.stroke(divider, with: .color(Theme.ink.opacity(0.1)), lineWidth: 1)
                let label = context.resolve(Text("C\(pitch / 12 - 1)").font(Theme.font(10, .bold)).foregroundStyle(Theme.muted))
                context.draw(label, at: CGPoint(x: left - 6, y: rect.midY), anchor: .trailing)
            }
        }

        // The loop that plays, or the one that a slide is setting, as a band of the accent across the rows.
        let accent = NotesAccent.color(scheme)
        if let loop = dragged.map({ (min($0.from, $0.to), max($0.from, $0.to)) }) ?? model.player.loop.map({ ($0.lowerBound, $0.upperBound) }) {
            let from = max(left, lineX + CGFloat(loop.0 - now) * speed), to = min(size.width, lineX + CGFloat(loop.1 - now) * speed)
            if to > from {
                let band = CGRect(x: from, y: rollTop - 4, width: to - from, height: rowHeight * CGFloat(rows) + 8)
                context.fill(Path(roundedRect: band, cornerRadius: 5), with: .color(accent.opacity(0.14)))
                context.stroke(Path(roundedRect: band, cornerRadius: 5), with: .color(accent.opacity(0.5)), lineWidth: 1)
            }
        }

        let honey = Color(Theme.honey)
        var lit = context
        lit.addFilter(.shadow(color: Color(Theme.oklch(0.8, 0.16, 74, scheme == .dark ? 0.8 : 0.6)), radius: 6))
        for note in notes {
            let x = lineX + CGFloat(note.start - now) * speed
            let width = max(3, CGFloat(note.duration) * speed - 1.5)
            guard x + width > left, x < size.width else { continue }
            let rect = CGRect(x: max(left, x), y: y(of: note.pitch) + 1, width: min(width, x + width - left), height: max(2, rowHeight - 2))
            let shape = Path(roundedRect: rect, cornerRadius: min(4, rect.height / 2))
            let playing = note.start <= now && now < note.start + note.duration
            if playing {
                lit.fill(shape, with: .color(honey))
            } else {
                context.fill(shape, with: .color(honey.opacity(note.start + note.duration <= now ? 0.35 : 0.7)))
            }
        }

        var playhead = Path()
        playhead.move(to: CGPoint(x: lineX, y: rollTop - 6))
        playhead.addLine(to: CGPoint(x: lineX, y: rollTop + rowHeight * CGFloat(rows) + 6))
        context.stroke(playhead, with: .color(Theme.ink.opacity(0.8)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
    }
}
