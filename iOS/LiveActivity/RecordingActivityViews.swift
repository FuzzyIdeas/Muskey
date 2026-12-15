import AppIntents
import SwiftUI
import UIKit

// The recording's Live Activity: the Lock Screen card and the pieces of the Dynamic Island. Compiled into the app as
// well, for the render tests.

/// The activity's colours: the web remote's palette (LivePalette) and the record red of the recording screen. The
/// card's colours come from RecordingColors.xcassets, because the extension draws the activity ahead of time: a named
/// colour is resolved where the activity shows, in the Lock Screen's light or dark appearance, while a dynamic UIColor
/// or a branch on the colour scheme is resolved in the extension and stays dark on a light Lock Screen.
struct RecordingPalette {
    let ink: Color
    let muted: Color
    let background: Color
    /// oklch(0.6 0.21 26) in light mode, oklch(0.68 0.2 26) in dark mode.
    let red: Color

    static let card = RecordingPalette(ink: Color("RecordingInk"), muted: Color("RecordingMuted"),
                                       background: Color("RecordingBackground"), red: Color("RecordingRed"))
    /// The Dynamic Island is black in both modes.
    static let island = RecordingPalette(ink: .white, muted: .white.opacity(0.55), background: .black,
                                         red: Color(LivePalette.rgb(252, 88, 82, 1)))
}

/// Where a piece of the activity is drawn: on the Lock Screen's card, or in the Dynamic Island.
enum RecordingActivitySurface {
    case card, island

    var palette: RecordingPalette { self == .island ? .island : .card }
}

/// The red dot: full while recording, honey while playing the recording back, faint while paused.
struct RecordingDot: View {
    let state: RecordingActivityAttributes.ContentState
    var surface = RecordingActivitySurface.card
    var size: CGFloat = 9

    var body: some View {
        Circle()
            .fill(state.playing ? LivePalette.honey : surface.palette.red)
            .opacity(state.running ? 1 : 0.35)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// The playhead's time: a timer text that iOS moves while the time runs, and a plain text while paused.
struct RecordingTime: View {
    let state: RecordingActivityAttributes.ContentState
    var surface = RecordingActivitySurface.card
    var fontSize: CGFloat = 15

    var body: some View {
        Group {
            if state.running {
                // A timer text takes all the width it is offered, so it gets the width of the longest time it can show
                // before the next update.
                Text(timerInterval: state.timerRange, pauseTime: nil, countsDown: false, showsHours: true)
                    .frame(width: Self.width(time: state.time(at: Date()), fontSize: fontSize), alignment: .leading)
            } else {
                Text(Self.text(state.elapsed))
                    .fixedSize()
            }
        }
        .font(.system(size: fontSize, weight: .bold, design: .rounded))
        .monospacedDigit()
        .foregroundStyle(surface.palette.ink)
        .lineLimit(1)
        // Never cut short: a time wider than its measured width is drawn smaller.
        .minimumScaleFactor(0.6)
        .multilineTextAlignment(.leading)
    }

    /// The time as the timer text shows it: "1:14", or "1:02:05" from an hour.
    static func text(_ time: TimeInterval) -> String {
        let seconds = max(0, Int(time))
        let h = seconds / 3600, m = seconds / 60 % 60, s = seconds % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// The width of "0:00", "00:00" or "0:00:00", whichever the time needs a few seconds from now, with some room to
    /// spare: the Lock Screen draws the text a little wider than UIKit measures it, and wider again with Bold Text.
    static func width(time: TimeInterval, fontSize: CGFloat) -> CGFloat {
        let sample = time >= 3595 ? "0:00:00" : time >= 595 ? "00:00" : "0:00"
        var font = UIFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .heavy)
        if let rounded = font.fontDescriptor.withDesign(.rounded) { font = UIFont(descriptor: rounded, size: fontSize) }
        return ceil((sample as NSString).size(withAttributes: [.font: font]).width * 1.08) + 2
    }
}

/// Six level bars, the oldest on the left: red while recording, honey while playing back, and none while paused.
struct RecordingBars: View {
    let state: RecordingActivityAttributes.ContentState
    var surface = RecordingActivitySurface.card
    var height: CGFloat = 14
    var barWidth: CGFloat = 3
    var spacing: CGFloat = 2.5

    var body: some View {
        let colour = state.playing ? LivePalette.honey : surface.palette.red
        HStack(alignment: .center, spacing: spacing) {
            if state.running {
                ForEach(0 ..< 6, id: \.self) { i in
                    let level = i < state.levels.count ? state.levels[i] : 0
                    // A bar grows from a dot, so a quiet level still shows.
                    Capsule()
                        .fill(colour)
                        .frame(width: barWidth, height: barWidth + (height - barWidth) * CGFloat(min(1, max(0, level))))
                }
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// The round red button: two white bars that pause while the time runs, a white dot that records while paused.
struct RecordingButton: View {
    let state: RecordingActivityAttributes.ContentState
    var surface = RecordingActivitySurface.card
    var size: CGFloat = 48

    var body: some View {
        Button(intent: RecordingToggleIntent(pause: state.running)) {
            ZStack {
                Circle().fill(surface.palette.red)
                if state.running {
                    HStack(spacing: size * 0.1) {
                        bar
                        bar
                    }
                } else {
                    Circle().fill(.white).frame(width: size * 0.4, height: size * 0.4)
                }
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(state.running ? "Pause" : "Record")
    }

    private var bar: some View {
        RoundedRectangle(cornerRadius: size * 0.035, style: .continuous)
            .fill(.white)
            .frame(width: size * 0.1, height: size * 0.34)
    }
}

/// Mark: drops a marker at the playhead while the time runs, with the number of markers beside the flag once there are
/// any. Faint while paused, when it does nothing.
struct RecordingMarkButton: View {
    let state: RecordingActivityAttributes.ContentState
    var surface = RecordingActivitySurface.card
    var size: CGFloat = 44

    var body: some View {
        let palette = surface.palette
        Button(intent: RecordingMarkIntent()) {
            HStack(spacing: size * 0.08) {
                Image(systemName: "flag.fill")
                    .font(.system(size: size * 0.34, weight: .semibold))
                if state.marks > 0 {
                    Text("\(state.marks)")
                        .font(.system(size: size * 0.34, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                }
            }
            .foregroundStyle(palette.ink)
            .padding(.horizontal, state.marks > 0 ? size * 0.26 : 0)
            .frame(minWidth: size, minHeight: size)
            .background(palette.muted.opacity(surface == .island ? 0.35 : 0.16), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(state.running ? 1 : 0.4)
        .accessibilityLabel("Mark")
        .accessibilityValue(state.marks > 0 ? "\(state.marks)" : "")
    }
}

/// The name, and the key and tempo under it.
struct RecordingTitle: View {
    let state: RecordingActivityAttributes.ContentState
    var surface = RecordingActivitySurface.card
    var nameSize: CGFloat = 16

    var body: some View {
        let palette = surface.palette
        VStack(alignment: .leading, spacing: 1) {
            Text(state.name)
                .font(.system(size: nameSize, weight: .semibold, design: .rounded))
                .foregroundStyle(palette.ink)
                .lineLimit(1)
            if !state.details.isEmpty {
                Text(state.details)
                    .font(.system(size: nameSize - 2, weight: .medium, design: .rounded))
                    .foregroundStyle(palette.muted)
                    .lineLimit(1)
            }
        }
    }
}

/// The session view's colour of a kind: a named colour on the card, which is resolved in the Lock Screen's appearance,
/// and the dark one in the Dynamic Island, which is black.
extension RecordingHeard {
    func color(_ surface: RecordingActivitySurface) -> Color {
        switch (surface, self) {
        case (.card, .music): Color("RecordingMusic")
        case (.card, .speech): Color("RecordingSpeech")
        case (.card, .noise): Color("RecordingNoise")
        case (.card, .silence): Color("RecordingSilence")
        case (.island, .music): LivePalette.honey
        case (.island, .speech): Color(LivePalette.rgb(158, 224, 77))
        case (.island, .noise): Color(LivePalette.rgb(255, 107, 97))
        case (.island, .silence): Color(LivePalette.rgb(128, 179, 242))
        }
    }
}

/// The kind heard now: its glyph in its colour and its name, on a faint wash of the colour.
struct RecordingKindPill: View {
    let heard: RecordingHeard
    var surface = RecordingActivitySurface.card
    var fontSize: CGFloat = 13

    var body: some View {
        let colour = heard.color(surface)
        HStack(spacing: 4) {
            Image(systemName: heard.symbol)
                .font(.system(size: fontSize * 0.85, weight: .semibold))
                .foregroundStyle(colour)
            Text(heard.title)
                .font(.system(size: fontSize, weight: .semibold, design: .rounded))
                .foregroundStyle(surface.palette.ink)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .frame(height: fontSize + 9)
        .background(colour.opacity(surface == .island ? 0.24 : 0.18), in: Capsule())
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// The last five minutes, the oldest on the left: a bar for every five seconds in the colour of its kind, and a faint
/// one for time before the recording or not sorted yet.
struct RecordingKindStrip: View {
    let state: RecordingActivityAttributes.ContentState
    var surface = RecordingActivitySurface.card
    var height: CGFloat = 12

    var body: some View {
        let faint = surface.palette.muted.opacity(0.22)
        HStack(spacing: 1) {
            ForEach(Array(state.history.enumerated()), id: \.offset) { _, letter in
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(RecordingHeard(letter: letter)?.color(surface) ?? faint)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .opacity(state.running ? 1 : 0.6)
        .accessibilityElement()
        .accessibilityLabel("Last 5 minutes")
    }
}

/// The row under the name: the kind heard now and the strip of the last five minutes, or the line that says the
/// recording stopped itself. Nothing while playing.
struct RecordingKindRow: View {
    let state: RecordingActivityAttributes.ContentState
    var surface = RecordingActivitySurface.card
    var fontSize: CGFloat = 13

    var body: some View {
        if state.stoppedBySilence {
            HStack(spacing: 6) {
                Image(systemName: RecordingHeard.silence.symbol)
                    .font(.system(size: fontSize * 0.85, weight: .semibold))
                    .foregroundStyle(RecordingHeard.silence.color(surface))
                Text("Stopped after 10 minutes of silence")
                    .font(.system(size: fontSize, weight: .semibold, design: .rounded))
                    .foregroundStyle(surface.palette.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: fontSize + 9)
            .accessibilityElement(children: .combine)
        } else if !state.history.isEmpty {
            HStack(spacing: 8) {
                if let heard = state.heard {
                    RecordingKindPill(heard: heard, surface: surface, fontSize: fontSize)
                }
                RecordingKindStrip(state: state, surface: surface, height: fontSize - 1)
            }
            .frame(height: fontSize + 9)
        }
    }
}

/// The Lock Screen card: the dot, the time and the level on top, the name and the key and tempo under them, and the
/// buttons on the right, with the kind heard now and the strip of the last five minutes under all of them.
struct RecordingLockScreenView: View {
    let state: RecordingActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .center, spacing: 8) {
                        RecordingDot(state: state, size: 10)
                        RecordingTime(state: state, fontSize: 22)
                        RecordingBars(state: state, height: 18)
                    }
                    RecordingTitle(state: state)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                RecordingMarkButton(state: state, size: 44)
                RecordingButton(state: state, size: 52)
            }
            RecordingKindRow(state: state)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }
}

/// The Dynamic Island's compact leading side: the dot and the time.
struct RecordingIslandClock: View {
    let state: RecordingActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 6) {
            RecordingDot(state: state, surface: .island, size: 8)
            RecordingTime(state: state, surface: .island, fontSize: 15)
        }
        .padding(.leading, 2)
    }
}

/// The Dynamic Island's compact trailing side: the glyph of the kind heard now, in its colour, and the level bars.
struct RecordingIslandLevel: View {
    let state: RecordingActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 5) {
            if let heard = state.heard {
                Image(systemName: heard.symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(heard.color(.island))
                    .accessibilityLabel(heard.title)
            }
            RecordingBars(state: state, surface: .island, height: 14, barWidth: 3, spacing: 2)
        }
        .padding(.trailing, 2)
    }
}

/// The expanded Dynamic Island's leading region: the dot and a large time.
struct RecordingIslandExpandedClock: View {
    let state: RecordingActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 8) {
            RecordingDot(state: state, surface: .island, size: 10)
            RecordingTime(state: state, surface: .island, fontSize: 28)
        }
        .padding(.leading, 6)
        .frame(maxHeight: .infinity, alignment: .center)
    }
}

/// The expanded Dynamic Island's bottom region: the name, the key and tempo, and the level, with the kind heard now
/// and the strip of the last five minutes under them.
struct RecordingIslandExpandedDetails: View {
    let state: RecordingActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                RecordingTitle(state: state, surface: .island)
                    .frame(maxWidth: .infinity, alignment: .leading)
                RecordingBars(state: state, surface: .island, height: 20, barWidth: 3.5, spacing: 2.5)
            }
            RecordingKindRow(state: state, surface: .island)
        }
        .padding(.horizontal, 6)
    }
}
