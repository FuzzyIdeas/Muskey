import SwiftUI

/// The library sync's pill, opened by a tap: its state, the Mac, the files and bytes done, and Pause or Resume beside
/// Settings. A tap that opened Settings would jump away from what the pill shows, so the pill opens in place and
/// Settings is one of its buttons. The card closes once the sync is gone from the pill.
struct SongsSyncCard: View {
    let state: SongsState
    let close: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        let activity = SyncActivity.shared
        let run = activity.run ?? activity.paused
        VStack(alignment: .leading, spacing: 14) {
            if let work = SongsWork.pill(model, state).first(where: { $0.kind == .sync }) {
                HStack(spacing: 12) {
                    SongsWorkDisc(work: work)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(work.title)
                            .themeFont(17, .bold)
                            .foregroundStyle(Theme.ink)
                        status(work, run: run)
                    }
                }
                if let run, !work.failed { values(run) }
                buttons(work)
            }
        }
        .padding(16)
        .frame(width: 320, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sync-card")
    }

    @ViewBuilder private func status(_ work: SongsWork, run: SyncActivity.Run?) -> some View {
        if work.failed {
            SettingsStatus(text: work.line, color: Theme.redText, id: "sync-card-status")
        } else if work.paused {
            SettingsStatus(text: "Paused", id: "sync-card-status")
        } else if (run?.total ?? 0) == 0 {
            SettingsStatus(text: "Comparing folders", color: Theme.honeyText, id: "sync-card-status")
        } else {
            SettingsStatus(text: "Syncing", color: Theme.honeyText, id: "sync-card-status")
        }
    }

    private func values(_ run: SyncActivity.Run) -> some View {
        VStack(spacing: 0) {
            value("Mac", run.mac)
            if run.total > 0 {
                Divider()
                value("Files", SongsWork.syncFiles(run), id: "sync-card-files")
            }
            if run.bytesTotal > 0 {
                Divider()
                value("Size", Self.size(done: run.bytesDone, total: run.bytesTotal))
            }
        }
    }

    private func value(_ name: String, _ text: String, id: String? = nil) -> some View {
        HStack(spacing: 10) {
            Text(name)
                .themeFont(15)
                .foregroundStyle(Theme.muted)
            Spacer(minLength: 10)
            Text(text)
                .themeFont(15, .semibold)
                .monospacedDigit()
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .accessibilityIdentifier(id ?? "")
        }
        .frame(height: 36)
    }

    private func buttons(_ work: SongsWork) -> some View {
        HStack(spacing: 10) {
            switch work.control {
            case .pause:
                SongsCapsuleButton(title: "Pause", systemImage: "pause.fill", height: 40, fill: true) {
                    Haptics.tick()
                    SongsWorkActions.pause(work, model: model, state: state)
                }
                .accessibilityIdentifier("sync-card-pause")
            case .resume:
                SongsCapsuleButton(title: "Resume", systemImage: "play.fill", tint: Theme.honeyTint, textColor: Theme.honeyText, height: 40, fill: true) {
                    Haptics.tick()
                    SongsWorkActions.resume(work, model: model, state: state)
                }
                .accessibilityIdentifier("sync-card-resume")
            case .retry:
                SongsCapsuleButton(title: "Retry", systemImage: "arrow.clockwise", tint: Theme.redTint, textColor: Theme.redText, height: 40, fill: true) {
                    Haptics.tick()
                    SongsWorkActions.retry(work, model: model, state: state)
                }
                .accessibilityIdentifier("sync-card-retry")
            default:
                EmptyView()
            }
            SongsCapsuleButton(title: "Settings", systemImage: "gearshape", height: 40, fill: true) {
                close()
                // The sheet waits for the popover to go, or iOS refuses to present it.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(350))
                    state.showSettings = true
                }
            }
            .accessibilityIdentifier("sync-card-settings")
        }
    }

    /// `0.5 GB of 1.9 GB`, or megabytes for a sync under a gigabyte.
    static func size(done: Int64, total: Int64) -> String {
        if total >= 1_000_000_000 {
            return String(format: "%.1f GB of %.1f GB", Double(done) / 1e9, Double(total) / 1e9)
        }
        return "\(Int((Double(done) / 1e6).rounded())) MB of \(Int((Double(total) / 1e6).rounded())) MB"
    }
}
