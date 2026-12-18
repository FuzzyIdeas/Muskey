import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// The accurate separation of a song on a paired Mac, on the Lock Screen and in the Dynamic Island: the song, the Mac
/// and the step, a bar, and Stop, with Resume before it while the separation is paused. While the Mac separates, the bar
/// and the time left run on their own toward the time that the Mac gave.
struct SeparationLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SeparationActivityAttributes.self) { context in
            SeparationLockScreenView(title: context.attributes.title, state: context.state, stale: context.isStale)
                .activityBackgroundTint(LivePalette.background)
                .activitySystemActionForegroundColor(LivePalette.ink)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    SeparationGlyph(state: context.state, size: 40)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    SeparationButtons(state: context.state, size: 40)
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    SeparationTitle(title: context.attributes.title, state: context.state, stale: context.isStale, island: true)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    SeparationBar(state: context.state, island: true)
                        .padding(.horizontal, 4)
                }
            } compactLeading: {
                Image(systemName: "wand.and.sparkles")
                    .foregroundStyle(LivePalette.honey)
            } compactTrailing: {
                SeparationCompactValue(state: context.state)
            } minimal: {
                SeparationRing(state: context.state)
            }
            .keylineTint(LivePalette.honey)
        }
    }
}

struct SeparationLockScreenView: View {
    let title: String
    let state: SeparationActivityAttributes.ContentState
    let stale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                SeparationGlyph(state: state, size: 44)
                SeparationTitle(title: title, state: state, stale: stale, island: false)
                    .frame(maxWidth: .infinity, alignment: .leading)
                SeparationButtons(state: state, size: 44)
            }
            SeparationBar(state: state, island: false)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }
}

/// The wand of Run More Accurate Stem Separation on a honey disc, a checkmark once it is done, and a red mark after a
/// failure.
private struct SeparationGlyph: View {
    let state: SeparationActivityAttributes.ContentState
    let size: CGFloat

    var body: some View {
        let symbol = switch state.step {
        case .done: "checkmark"
        case .failed: "exclamationmark"
        case .paused: "pause.fill"
        default: "wand.and.sparkles"
        }
        Image(systemName: symbol)
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(state.step == .failed ? Color.red : LivePalette.honey)
            .frame(width: size, height: size)
            .background(Circle().fill((state.step == .failed ? Color.red : LivePalette.honey).opacity(0.18)))
    }
}

/// The song's title, and the line under it with the time left as a timer while the bar runs. Past the time that the
/// Mac gave, the line says when the app last heard from the Mac.
private struct SeparationTitle: View {
    let title: String
    let state: SeparationActivityAttributes.ContentState
    let stale: Bool
    let island: Bool

    var body: some View {
        VStack(alignment: island ? .center : .leading, spacing: 2) {
            Text(title)
                .font(.system(size: island ? 15 : 16, weight: .bold, design: .rounded))
                .foregroundStyle(island ? .white : LivePalette.ink)
                .lineLimit(1)
            line
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(state.step == .failed ? Color.red : island ? Color.white.opacity(0.6) : LivePalette.muted)
                .monospacedDigit()
                .lineLimit(1)
        }
    }

    private var line: Text {
        if stale {
            return Text("\(state.line) · checked at \(Text(state.checked, style: .time))")
        }
        if state.runs, let until = state.until {
            return Text("\(state.line) · \(Text(timerInterval: Date.now ... max(until, .now), countsDown: true)) left")
        }
        return Text(state.line)
    }
}

/// The part done: a bar that fills toward the Mac's time while it separates, and stands still otherwise.
private struct SeparationBar: View {
    let state: SeparationActivityAttributes.ContentState
    let island: Bool

    var body: some View {
        Group {
            if state.runs, let from = state.from, let until = state.until, until > from {
                ProgressView(timerInterval: from ... until, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
            } else {
                ProgressView(value: state.progress)
            }
        }
        .progressViewStyle(.linear)
        .tint(state.step == .failed ? Color.red : state.step == .paused ? LivePalette.honey.opacity(0.55) : LivePalette.honey)
        .labelsHidden()
    }
}

/// Stop while the separation runs, Resume and Stop while it is paused, nothing once it ended.
private struct SeparationButtons: View {
    let state: SeparationActivityAttributes.ContentState
    let size: CGFloat

    var body: some View {
        HStack(spacing: 8) {
            if state.step == .paused {
                Button(intent: SeparationResumeIntent()) {
                    Image(systemName: "play.fill")
                        .font(.system(size: size * 0.36, weight: .bold))
                        .foregroundStyle(LivePalette.honeyInk)
                        .frame(width: size, height: size)
                        .background(Circle().fill(LivePalette.honey))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Resume accurate stem separation")
            }
            if state.step != .done, state.step != .failed {
                Button(intent: SeparationStopIntent()) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: size * 0.32, weight: .bold))
                        .foregroundStyle(LivePalette.ink)
                        .frame(width: size, height: size)
                        .background(Circle().fill(LivePalette.muted.opacity(0.22)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Stop accurate stem separation")
            }
        }
    }
}

/// The compact trailing side of the Dynamic Island: the time left while the bar runs, the percentage otherwise.
private struct SeparationCompactValue: View {
    let state: SeparationActivityAttributes.ContentState

    var body: some View {
        Group {
            if state.runs, let until = state.until {
                Text(timerInterval: Date.now ... max(until, .now), countsDown: true)
                    .frame(maxWidth: 46)
            } else if state.step == .done {
                Image(systemName: "checkmark")
            } else if state.step == .paused {
                Image(systemName: "pause.fill")
            } else {
                Text("\(Int((state.progress * 100).rounded(.down)))%")
            }
        }
        .font(.system(size: 14, weight: .semibold, design: .rounded))
        .monospacedDigit()
        .foregroundStyle(LivePalette.honey)
    }
}

/// The minimal Dynamic Island: a ring of the part done.
private struct SeparationRing: View {
    let state: SeparationActivityAttributes.ContentState

    var body: some View {
        Group {
            if state.runs, let from = state.from, let until = state.until, until > from {
                ProgressView(timerInterval: from ... until, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
            } else {
                ProgressView(value: state.progress)
            }
        }
        .progressViewStyle(.circular)
        .tint(LivePalette.honey)
        .labelsHidden()
    }
}
