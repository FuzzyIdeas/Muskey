import ActivityKit
import SwiftUI
import WidgetKit

/// An album that a paired Mac adds, on the Lock Screen and in the Dynamic Island: its name, the Mac and the songs done,
/// and a bar. A tap opens Muskey, where Stop is.
struct AlbumLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AlbumActivityAttributes.self) { context in
            AlbumLockScreenView(title: context.attributes.title, state: context.state, stale: context.isStale)
                .activityBackgroundTint(LivePalette.background)
                .activitySystemActionForegroundColor(LivePalette.ink)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    AlbumGlyph(state: context.state, size: 40)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    AlbumTitle(title: context.attributes.title, state: context.state, stale: context.isStale, island: true)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    AlbumBar(state: context.state)
                        .padding(.horizontal, 4)
                }
            } compactLeading: {
                Image(systemName: "square.stack")
                    .foregroundStyle(LivePalette.honey)
            } compactTrailing: {
                Text(context.state.total > 0 ? "\(context.state.completed)/\(context.state.total)" : "")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(LivePalette.honey)
            } minimal: {
                ProgressView(value: context.state.progress ?? 0)
                    .progressViewStyle(.circular)
                    .tint(LivePalette.honey)
            }
            .keylineTint(LivePalette.honey)
        }
    }
}

struct AlbumLockScreenView: View {
    let title: String
    let state: AlbumActivityAttributes.ContentState
    let stale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                AlbumGlyph(state: state, size: 44)
                AlbumTitle(title: title, state: state, stale: stale, island: false)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            AlbumBar(state: state)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }
}

/// The stack of an album on a honey disc, a checkmark once it is added, a pause while it is stopped, and a red mark after
/// a failure.
private struct AlbumGlyph: View {
    let state: AlbumActivityAttributes.ContentState
    let size: CGFloat

    var body: some View {
        let symbol = switch state.step {
        case .added: "checkmark"
        case .failed: "exclamationmark"
        case .stopped: "pause.fill"
        case .adding: "square.stack"
        }
        let tint = state.step == .failed ? Color.red : LivePalette.honey
        Image(systemName: symbol)
            .font(.system(size: size * 0.4, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(Circle().fill(tint.opacity(0.18)))
    }
}

private struct AlbumTitle: View {
    let title: String
    let state: AlbumActivityAttributes.ContentState
    let stale: Bool
    let island: Bool

    var body: some View {
        VStack(alignment: island ? .center : .leading, spacing: 2) {
            Text(title)
                .font(.system(size: island ? 15 : 16, weight: .bold, design: .rounded))
                .foregroundStyle(island ? .white : LivePalette.ink)
                .lineLimit(1)
            Group {
                if stale {
                    Text("\(state.line) · checked at \(Text(state.checked, style: .time))")
                } else {
                    Text(state.line)
                }
            }
            .font(.system(size: 13, weight: .medium, design: .rounded))
            .foregroundStyle(state.step == .failed ? Color.red : island ? Color.white.opacity(0.6) : LivePalette.muted)
            .monospacedDigit()
            .lineLimit(1)
        }
    }
}

private struct AlbumBar: View {
    let state: AlbumActivityAttributes.ContentState

    var body: some View {
        ProgressView(value: state.step == .added ? 1 : state.progress ?? 0)
            .progressViewStyle(.linear)
            .tint(state.step == .failed ? Color.red : state.step == .stopped ? LivePalette.honey.opacity(0.55) : LivePalette.honey)
            .labelsHidden()
    }
}
