import SwiftUI

/// The line under the artist of an album that Export made of a long recording: the day it was recorded and the place
/// of its photos, how many marks its tracks hold, and Edit parts, which opens the recording in the session view.
struct SessionAlbumLine: View {
    let album: Album
    @Environment(AppModel.self) private var model
    @State private var info: SessionAlbumInfo?

    var body: some View {
        HStack(spacing: 8) {
            if let info {
                Text(info.line)
                    .font(Theme.font(13, .semibold))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                    .accessibilityIdentifier("session-album-line")
                if info.marks > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "flag.fill")
                            .font(.system(size: 10, weight: .semibold))
                        Text("\(info.marks)")
                            .font(Theme.font(12, .bold))
                            .monospacedDigit()
                    }
                    .foregroundStyle(Theme.muted)
                    .padding(.horizontal, 7)
                    .frame(height: 22)
                    .background(Theme.fill, in: .capsule)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(info.marks == 1 ? "1 mark" : "\(info.marks) marks")
                }
            }
            Spacer(minLength: 0)
            if let id = info?.id {
                Button {
                    Haptics.tap()
                    model.openSession(id)
                } label: {
                    Label("Edit parts", systemImage: "waveform")
                        .font(Theme.font(13, .semibold))
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(Theme.fill, in: .capsule)
                }
                .buttonStyle(PressStyle())
                .accessibilityIdentifier("session-album-edit")
            }
        }
        .frame(minHeight: 28)
        .task(id: album.id) { info = await SessionAlbumInfo.load(album) }
    }
}

/// What the line under a session album's artist shows, read from the recording's project.
struct SessionAlbumInfo: Equatable, Sendable {
    /// The recording's id, nil when its project is gone and Edit parts has nothing to open.
    var id: String?
    /// "14 December 2026 · Cluj-Napoca".
    var line: String
    var marks: Int

    @MainActor
    static func load(_ album: Album) async -> SessionAlbumInfo? {
        guard let session = album.songs.lazy.compactMap(\.session).first else { return nil }
        guard let uuid = UUID(uuidString: session) else { return nil }
        let folder = StudioFolders.live.project(uuid)
        let file = await Task.detached(priority: .utility) { RecordingProjectFile.load(folder) }.value
        guard let file else {
            // Without the project, the date that the tracks came to the library.
            return SessionAlbumInfo(id: nil, line: SessionExport.longDate(album.sessionDate), marks: 0)
        }
        let parts = file.album?.tracks.flatMap(\.parts) ?? []
        let marks = (file.state.markers ?? []).count { mark in parts.contains { $0.contains(mark.time) } }
        let line = [SessionExport.longDate(file.created), file.album?.place].compactMap { $0 }.joined(separator: " · ")
        return SessionAlbumInfo(id: session, line: line, marks: marks)
    }
}
