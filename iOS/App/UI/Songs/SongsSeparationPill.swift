import SwiftUI

/// The accurate separation that this iPhone asked a Mac for, at the bottom of the songs face, from the start until its
/// stems are on the iPhone: the song's record with a ring of the part done, its title, the step and the time left, and
/// Stop, Resume while it is paused, or Retry after a failure. It shows the separation wherever the songs face is, also
/// after iOS closed the app, while the player shows it only for its own song. A tap plays the song, whose Instruments
/// header has the same controls.
struct SongsSeparationPill: View {
    let state: SongsState
    let glass: Namespace.ID
    @Environment(AppModel.self) private var model

    /// The pill shows: a separation was asked for, and it isn't a Mac that separates another song.
    static func shows(_ model: AppModel) -> Bool {
        guard model.accurate.request != nil, let phase = model.accurate.phase else { return false }
        if case .busy = phase { return false }
        return true
    }

    var body: some View {
        let accurate = model.accurate
        if let request = accurate.request, let phase = accurate.phase {
            let song = accurate.requestSong
            let failed = if case .failed = phase { true } else { false }
            HStack(spacing: 10) {
                Button {
                    guard let song else { return }
                    Haptics.tap()
                    state.play(song, .single)
                } label: {
                    HStack(spacing: 10) {
                        record(song, progress: phase.progress, failed: failed)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(request.title)
                                .themeFont(15, .bold)
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                            Text(line(phase))
                                .themeFont(13)
                                .monospacedDigit()
                                .foregroundStyle(failed ? Theme.redText : Theme.muted)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Accurate stem separation of \(quotedName(request.title))")
                .accessibilityValue(line(phase))
                .accessibilityHint(song == nil ? "" : "Plays the song")
                .accessibilityIdentifier("separationPill")
                action(phase)
            }
            .padding(.leading, 4)
            .padding(.trailing, 8)
            .frame(height: SongsFloatingControls.size)
            .glassEffect(.regular.interactive(), in: .capsule)
            .glassEffectID("separation", in: glass)
            .contextMenu { menu(phase, song: song) }
        }
    }

    /// The song's record inside a ring of the part done: honey while it runs, resting while it is paused, red after a
    /// failure.
    private func record(_ song: Song?, progress: Double, failed: Bool) -> some View {
        ZStack {
            Circle().stroke(Theme.fill, lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: failed ? 1 : max(0.02, min(1, progress)))
                .stroke(failed ? Theme.redText : SongsPalette.honey, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 0.3), value: progress)
            SongsRecord(song: song, size: 30, shadow: false)
        }
        .frame(width: 40, height: 40)
    }

    /// The step on the Mac, with the time left while it separates.
    private func line(_ phase: AccurateStems.Phase) -> String {
        let accurate = model.accurate
        let mac = accurate.requestMac?.name ?? "the Mac"
        if accurate.unreachable, !isEnded(phase) { return "\(mac) not reachable" }
        let percent = "\(Int((phase.progress * 100).rounded(.down)))%"
        return switch phase {
        case .sending: "Sending to \(mac) · \(percent)"
        case let .separating(_, seconds?): "Separating on \(mac) · \(AccurateTime.words(seconds)) left"
        case .separating: "Separating on \(mac) · \(percent)"
        case .waiting: "Waiting on \(mac) · \(percent)"
        case .paused: "Separation paused at \(percent)"
        case .downloading: "Downloading \(AccurateStems.instruments) instruments · \(percent)"
        case .failed: "Separation failed"
        case let .busy(other): "Busy with \(quotedName(other))"
        }
    }

    private func isEnded(_ phase: AccurateStems.Phase) -> Bool {
        switch phase {
        case .failed, .busy: true
        default: false
        }
    }

    /// Stop while it runs, Resume while it is paused, Retry after a failure; nothing while the Mac doesn't answer.
    @ViewBuilder
    private func action(_ phase: AccurateStems.Phase) -> some View {
        let accurate = model.accurate
        switch phase {
        case .failed, .busy:
            capsule("Retry", symbol: "arrow.clockwise", ink: Theme.redText, tint: Theme.redTint, id: "separationRetry") { accurate.retry() }
        case .paused where !accurate.unreachable:
            capsule("Resume", symbol: "play.fill", ink: Theme.honeyText, tint: Theme.honeyTint, id: "separationResume") { accurate.resume() }
        case _ where accurate.unreachable:
            EmptyView()
        default:
            Button {
                accurate.stop()
                Haptics.tick()
            } label: {
                Image(systemName: "stop.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.ink)
                    .frame(width: 32, height: 32)
                    .background(Theme.fill, in: .circle)
                    .contentShape(.circle)
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Stop accurate stem separation")
            .accessibilityIdentifier("separationStop")
        }
    }

    private func capsule(_ title: String, symbol: String, ink: Color, tint: Color, id: String, action: @escaping () -> Void) -> some View {
        Button {
            action()
            Haptics.tick()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .bold))
                Text(title)
                    .themeFont(13, .bold)
            }
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(ink)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(tint, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(PressStyle())
        .accessibilityIdentifier(id)
    }

    @ViewBuilder
    private func menu(_ phase: AccurateStems.Phase, song: Song?) -> some View {
        let accurate = model.accurate
        if let song {
            Button("Play", systemImage: "play") { state.play(song, .single) }
        }
        switch phase {
        case .failed, .busy:
            Button("Retry", systemImage: "arrow.clockwise") { accurate.retry() }
            Button("Dismiss", systemImage: "xmark") { accurate.dismiss() }
        case .paused:
            Button("Resume Accurate Stem Separation", systemImage: "play.fill") { accurate.resume() }
            Button("Stop Accurate Stem Separation", systemImage: "stop.fill") { accurate.stop() }
        default:
            Button("Stop Accurate Stem Separation", systemImage: "stop.fill") { accurate.stop() }
        }
    }
}
