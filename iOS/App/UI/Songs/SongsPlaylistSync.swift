import SwiftUI

/// The symbol of Sync from YouTube Playlist, on its toggles and on the Sync button.
let playlistSyncSymbol = "arrow.triangle.2.circlepath"

/// The Sync button beside the artist's name on the page of an album that syncs with its playlist. The symbol turns
/// while a check runs, and the count of the new songs shows beside it while they download on the iPhone. A check that
/// failed turns the button red, with Retry beside it and an ✕ in its corner that dismisses the failure.
struct SongsPlaylistSyncButton: View {
    let album: Album
    let state: SongsState

    var body: some View {
        let syncs = PlaylistSyncs.shared
        if let entry = syncs.playlist(for: album) {
            let link = entry.link
            let activity = syncs.activity[link]
            let failed = activity == nil && syncs.failure(link) != nil
            HStack(spacing: 8) {
                Button { state.syncPlaylist(album) } label: { label(activity, failed: failed) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Sync from YouTube Playlist")
                    .accessibilityValue(value(activity))
                    .accessibilityIdentifier("album-sync")
                    .overlay(alignment: .topTrailing) {
                        if failed {
                            Button { syncs.dismissFailure(link) } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 7, weight: .heavy))
                                    .foregroundStyle(Theme.muted)
                                    .frame(width: 16, height: 16)
                                    .background(Theme.card, in: .circle)
                                    .overlay { Circle().strokeBorder(Theme.fill, lineWidth: 1) }
                                    .contentShape(Circle().inset(by: -6))
                            }
                            .buttonStyle(.plain)
                            .offset(x: 6, y: -6)
                            .accessibilityLabel("Dismiss")
                            .accessibilityIdentifier("album-sync-dismiss")
                        }
                    }
                if failed {
                    SongsCapsuleButton(title: "Retry", tint: Theme.redTint, textColor: Theme.redText, height: 26) { state.syncPlaylist(album) }
                        .accessibilityIdentifier("album-sync-retry")
                }
            }
            .animation(.easeOut(duration: 0.2), value: activity)
            .animation(.easeOut(duration: 0.2), value: failed)
        }
    }

    private func label(_ activity: PlaylistSyncActivity?, failed: Bool) -> some View {
        let count: String? = if case let .adding(completed, total) = activity { "\(completed) of \(total)" } else { nil }
        return HStack(spacing: 5) {
            Image(systemName: playlistSyncSymbol)
                .font(.system(size: 12, weight: .bold))
                .symbolEffect(.rotate, options: .repeat(.continuous), isActive: activity != nil)
            if let count {
                Text(count)
                    .monospacedDigit()
                    .font(Theme.font(13, .semibold))
                    .fixedSize()
            }
        }
        .foregroundStyle(failed ? Theme.redText : count != nil ? Theme.honeyText : Theme.ink)
        .padding(.horizontal, count != nil ? 10 : 0)
        .frame(minWidth: 34, minHeight: 26)
        .background(failed ? Theme.redTint : count != nil ? Theme.honeyTint : Theme.fill, in: .capsule)
        .contentShape(.capsule)
    }

    private func value(_ activity: PlaylistSyncActivity?) -> String {
        switch activity {
        case let .adding(completed, total): "\(completed) of \(total)"
        case .checking: "Checking"
        case nil: ""
        }
    }
}

/// Sync from YouTube Playlist in the More menu of an album made from a playlist whose songs change, while its songs sit
/// in one
/// folder of the Muskey folder.
struct SongsPlaylistSyncToggle: View {
    let album: Album
    let state: SongsState

    var body: some View {
        if album.playlistLink != nil, album.muskeyFolder != nil {
            Toggle(isOn: Binding(get: { PlaylistSyncs.shared.playlist(for: album) != nil }, set: { state.setPlaylistSync(album, on: $0) })) {
                Label("Sync from YouTube Playlist", systemImage: playlistSyncSymbol)
            }
            .accessibilityIdentifier("album-playlist-sync")
        }
    }
}

/// Sync from YouTube Playlist under a pasted playlist's head, which turns sync on for the album that Add Album makes of it.
struct SongsLinkSyncRow: View {
    let url: URL
    let state: SongsState

    var body: some View {
        Toggle(isOn: Binding(get: { state.linkSyncs(url) }, set: { state.setLinkSync(url, on: $0) })) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sync from YouTube Playlist")
                        .font(Theme.font(15, .semibold))
                        .foregroundStyle(Theme.ink)
                    // Always two lines: the text gets smaller on a narrow screen rather than taking a third line.
                    Text("Periodically check and download new songs added to this playlist on YouTube")
                        .font(Theme.font(13))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                }
            } icon: {
                Image(systemName: playlistSyncSymbol)
                    .font(Theme.font(15, .semibold))
                    .foregroundStyle(Theme.ink)
            }
        }
        .tint(Theme.honeyText)
        .frame(minHeight: 44)
        .listRowBackground(Theme.card)
        .accessibilityIdentifier("link-playlist-sync")
    }
}
