import SwiftUI
import UIKit

// The pieces of the record that the iPhone's player face turns (RecordView) and that Muskey on Apple TV turns in its
// Now Playing, kept in a file of their own so that the TV app compiles them without the rest of the player face.

/// The black vinyl with its grooves, drawn once: the grooves are circles, so they look the same at any angle.
struct Vinyl: View {
    let size: CGFloat

    var body: some View {
        Canvas { context, box in
            let center = CGPoint(x: box.width / 2, y: box.height / 2)
            let radius = box.width / 2
            context.fill(Path(ellipseIn: CGRect(origin: .zero, size: box)), with: .color(Theme.vinyl))
            var grooves = Path()
            var r: CGFloat = 2
            while r < radius - 0.4 {
                grooves.addEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
                r += 2.4
            }
            context.stroke(grooves, with: .color(Theme.groove), lineWidth: 0.8)
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        .overlay(Circle().strokeBorder(.white.opacity(0.04), lineWidth: 2))
        .shadow(color: Theme.shadow, radius: 14, y: 10)
    }
}

/// The cover as the record's label, dimmed while paused and more under a finger or while the song rewinds.
struct RecordLabel: View {
    enum State { case playing, paused, hot }
    let image: UIImage?
    let size: CGFloat
    let state: State

    var body: some View {
        let dim: Double = switch state {
        case .playing: 1
        case .paused: 0.7
        case .hot: 0.5
        }
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Theme.groove
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.3, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.3))
            }
        }
        .frame(width: size, height: size)
        .colorMultiply(Color(white: dim))
        .blur(radius: state == .hot ? 3 : state == .paused ? 0.6 : 0)
        .scaleEffect(state == .hot ? 1.08 : state == .paused ? 1.04 : 1)
        .frame(width: size, height: size)
        .clipShape(.circle)
        .background(Circle().fill(.black.opacity(0.35)).padding(-3))
        .animation(.easeOut(duration: 0.2), value: state)
    }
}

/// The hole in the middle of the label.
struct RecordSpindle: View {
    /// Points across: 9 on the iPhone's record, more on a record that is seen from further away.
    var side: CGFloat = 9

    var body: some View {
        Circle()
            .fill(Color(white: 0.95).shadow(.inner(color: .black.opacity(0.5), radius: side / 9, y: side / 9)))
            .frame(width: side, height: side)
    }
}

/// A light that stays still over the turning record.
struct RecordSheen: View {
    var body: some View {
        Circle()
            .fill(AngularGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .clear, location: 0.06),
                .init(color: .white.opacity(0.13), location: 0.12),
                .init(color: .clear, location: 0.2),
                .init(color: .clear, location: 0.5),
                .init(color: .white.opacity(0.1), location: 0.62),
                .init(color: .clear, location: 0.7),
                .init(color: .clear, location: 1),
            ], center: .center, startAngle: .degrees(-50), endAngle: .degrees(310)))
            .allowsHitTesting(false)
    }
}

/// The white play or pause glyph over the label, sized by the record.
struct RecordGlyph: View {
    /// The glyph is pause while the song plays, and play while it is paused.
    let playing: Bool
    let shown: Bool
    /// The record's size.
    let size: CGFloat

    var body: some View {
        Image(systemName: playing ? "pause.fill" : "play.fill")
            .font(.system(size: size * 0.54 * 0.36, weight: .bold))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.6), radius: 4, y: 1)
            // The play triangle sits a little right of the middle, where it looks centred.
            .offset(x: playing ? 0 : size * 0.54 * 0.36 * 0.07)
            .opacity(shown ? 1 : 0)
            .allowsHitTesting(false)
    }
}

/// The record's angle: it turns once every 7 seconds while the song plays (faster or slower with the tempo), keeps its
/// angle through a pause, and spins back with the backspin of a rewind.
struct RecordSpin {
    var base: Double = 0
    var since: Date?
    var rate: Double = 1
    var backAt: Date?

    static let backspinTurn = 468.0
    static let backspinDuration = 0.9
    /// The backspin starts fast and slows to a stop, like the web remote's `cubic-bezier(0.12, 0.8, 0.3, 1)`.
    static let backspinCurve = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.12, y: 0.8), endControlPoint: UnitPoint(x: 0.3, y: 1))

    private func turned(at date: Date) -> Double {
        base + (since.map { date.timeIntervalSince($0) * 360 / 7 * rate } ?? 0)
    }

    func angle(at date: Date) -> Double {
        var angle = turned(at: date)
        if let backAt {
            let t = min(1, max(0, date.timeIntervalSince(backAt) / Self.backspinDuration))
            angle -= Self.backspinTurn * Self.backspinCurve.value(at: t)
        }
        return angle
    }

    func backspinning(at date: Date) -> Bool {
        backAt.map { date.timeIntervalSince($0) < Self.backspinDuration } ?? false
    }

    mutating func set(playing: Bool, rate: Double, at date: Date = .now) {
        base = turned(at: date)
        since = playing ? date : nil
        self.rate = rate
    }

    mutating func backspin(at date: Date = .now) {
        if let backAt {
            let t = min(1, max(0, date.timeIntervalSince(backAt) / Self.backspinDuration))
            base -= Self.backspinTurn * Self.backspinCurve.value(at: t)
        }
        backAt = date
    }
}
