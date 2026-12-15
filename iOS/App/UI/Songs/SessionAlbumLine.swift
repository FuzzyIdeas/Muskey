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
                // The longest form that fits on one line: the full date, then a shorter date, then the date alone.
                ViewThatFits(in: .horizontal) {
                    ForEach(info.lines, id: \.self) { line in
                        Text(line).fixedSize()
                    }
                }
                .font(Theme.font(13, .semibold))
                .foregroundStyle(Theme.muted)
                .lineLimit(1)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(info.lines.first ?? "")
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
                    .padding(.horizontal, 8)
                    .frame(height: 28)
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
    var date: Date
    /// The town of the photos taken during the session, "Riverton".
    var place: String?
    var marks: Int

    /// The line in its longest form first: "14 December 2026 · Riverton", "14 Dec 2026 · Riverton", "14 Dec · Riverton",
    /// then "14 Dec 2026" alone.
    var lines: [String] {
        let dates = [SessionExport.longDate(date), SessionExport.shortDate(date, year: true), SessionExport.shortDate(date, year: false)]
        guard let place else { return [dates[0], dates[1]] }
        return dates.map { "\($0) · \(place)" } + [dates[1]]
    }

    @MainActor
    static func load(_ album: Album) async -> SessionAlbumInfo? {
        guard let session = album.songs.lazy.compactMap(\.session).first else { return nil }
        if ProcessInfo.processInfo.arguments.contains("--mock") {
            // The mock's session albums have no project; the one of the mock studio's session opens in Edit parts.
            return SessionAlbumInfo(id: session == MockRecordingStudio.sessionRow.id ? session : nil, date: album.sessionDate,
                                    place: "Riverton", marks: 3)
        }
        guard let uuid = UUID(uuidString: session) else { return nil }
        let folder = StudioFolders.live.project(uuid)
        let file = await Task.detached(priority: .utility) { RecordingProjectFile.load(folder) }.value
        guard let file else {
            // Without the project, the date that the tracks came to the library.
            return SessionAlbumInfo(id: nil, date: album.sessionDate, marks: 0)
        }
        let parts = file.album?.tracks.flatMap(\.parts) ?? []
        let marks = (file.state.markers ?? []).count { mark in parts.contains { $0.contains(mark.time) } }
        return SessionAlbumInfo(id: session, date: file.created, place: file.album?.place, marks: marks)
    }

    /// How many marks each track holds, by the track's file name.
    @MainActor
    static func marks(_ album: Album) async -> [String: Int] {
        guard let session = album.songs.lazy.compactMap(\.session).first else { return [:] }
        if ProcessInfo.processInfo.arguments.contains("--mock") {
            return Dictionary(uniqueKeysWithValues: album.songs.enumerated().compactMap { i, song in
                song.source.path.map { (($0 as NSString).lastPathComponent, i == 1 ? 2 : i == 0 ? 1 : 0) }
            })
        }
        guard let uuid = UUID(uuidString: session) else { return [:] }
        let folder = StudioFolders.live.project(uuid)
        return await Task.detached(priority: .utility) { () -> [String: Int] in
            guard let file = RecordingProjectFile.load(folder), let album = file.album else { return [:] }
            let markers = file.state.markers ?? []
            return Dictionary(album.tracks.map { track in
                (track.file, markers.count { mark in track.parts.contains { $0.contains(mark.time) } })
            }, uniquingKeysWith: { a, _ in a })
        }.value
    }

    /// The line under a track of a session album: its length, its tempo and its marks, "3:12 · 92 BPM · 2 marks".
    static func trackLine(_ song: Song, marks: Int?) -> String {
        let marked = marks.flatMap { $0 > 0 ? ($0 == 1 ? "1 mark" : "\($0) marks") : nil }
        return [timeText(song.duration), RecordingText.bpm(song.bpm), marked].compactMap { $0 }.joined(separator: " · ")
    }
}
